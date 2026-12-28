@preconcurrency import AVFoundation
import Combine
import CoreGraphics
@preconcurrency import CoreImage
import CoreImage.CIFilterBuiltins
@preconcurrency import CoreMedia
@preconcurrency import CoreVideo
import Foundation
import ImageIO
import FuguangCore
#if canImport(UIKit)
@preconcurrency import UIKit
#endif


// MARK: - Supporting Types

/// Camera permission status mirrored cleanly for SwiftUI presentation.
public enum CameraAuthorizationStatus: String, Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted

    init(avStatus: AVAuthorizationStatus) {
        switch avStatus {
        case .notDetermined: self = .notDetermined
        case .authorized: self = .authorized
        case .denied: self = .denied
        case .restricted: self = .restricted
        @unknown default: self = .denied
        }
    }
}

/// Capture encoding format selectable from Pro mode / Settings.
public enum CapturePhotoFormat: String, CaseIterable, Identifiable, Equatable, Sendable {
    case heif
    case raw
    case proRAW

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .heif: return "HEIF"
        case .raw: return "RAW"
        case .proRAW: return "ProRAW"
        }
    }
}

/// Flash control mode exposed on the viewfinder top bar (supports rear LED flash and front Retina screen flash).
public enum CameraFlashMode: String, CaseIterable, Identifiable, Equatable, Sendable {
    case auto
    case on
    case off

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动"
        case .on: return "开启"
        case .off: return "关闭"
        }
    }

    public var avFlashMode: AVCaptureDevice.FlashMode {
        switch self {
        case .auto: return .auto
        case .on: return .on
        case .off: return .off
        }
    }
}

/// Live viewfinder and export framing aspect ratio (`4:3` native sensor, `16:9` widescreen, `1:1` square).
public enum CaptureAspectRatio: String, CaseIterable, Identifiable, Equatable, Sendable {
    case ratio4x3 = "4:3"
    case ratio16x9 = "16:9"
    case ratio1x1 = "1:1"

    public var id: String { rawValue }

    /// Canonical `FuguangCore.AspectRatioPreset` associated with this capture framing mode.
    public var aspectRatioPreset: AspectRatioPreset {
        switch self {
        case .ratio4x3: return .original
        case .ratio16x9: return .ratio16x9
        case .ratio1x1: return .ratio1x1
        }
    }

    /// Orientation-aware export `AspectRatioPreset` so portrait `16:9` shots crop vertically (`9:16`)
    /// and landscape `16:9` shots crop horizontally (`16:9`), matching WYSIWYG viewfinder framing.
    public func exportAspectRatioPreset(for orientation: CameraInterfaceOrientation) -> AspectRatioPreset {
        switch self {
        case .ratio4x3:
            return .original
        case .ratio1x1:
            return .ratio1x1
        case .ratio16x9:
            return (orientation == .portrait) ? .ratio9x16 : .ratio16x9
        }
    }

    /// Maps a `FuguangCore.AspectRatioPreset` (e.g. from `HiddenFrameSuggestion`) to the closest live
    /// viewfinder capture aspect ratio.
    public static func from(preset: AspectRatioPreset) -> CaptureAspectRatio {
        switch preset {
        case .ratio16x9, .ratio9x16, .ratio239x100:
            return .ratio16x9
        case .ratio1x1:
            return .ratio1x1
        case .original, .ratio4x3, .ratio3x4, .ratio3x2, .ratio4x5:
            return .ratio4x3
        }
    }
}

/// Individual Autopilot telemetry fields that pulse briefly in warm Leica amber when AI updates them.
public enum TelemetryHighlightField: String, Hashable, CaseIterable, Sendable {
    case zoom
    case aperture
    case shutter
    case iso
    case kelvin
    case evBias
}

/// Thermal degradation tier driven automatically by `ProcessInfo.thermalState`.
public enum ThermalDegradationLevel: Int, Comparable, Equatable, Sendable {
    /// `.nominal` / `.fair` — full 60fps grading, 5fps analysis, live bokeh, auto-patrol enabled.
    case none = 0
    /// `.serious` — pauses auto-patrol and live preview virtual bokeh (export retains full quality).
    case moderate = 1
    /// `.critical` — suspends preview grading & analysis (pure hardware passthrough) to protect capture stability.
    case severe = 2

    public static func < (lhs: ThermalDegradationLevel, rhs: ThermalDegradationLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    init(thermalState: ProcessInfo.ThermalState) {
        switch thermalState {
        case .nominal, .fair:
            self = .none
        case .serious:
            self = .moderate
        case .critical:
            self = .severe
        @unknown default:
            self = .moderate
        }
    }
}

/// Errors emitted by `CameraEngine` capture and session operations.
public enum CameraEngineError: Error, LocalizedError, Sendable {
    case unauthorized
    case noCameraAvailable
    case sessionNotRunning
    case captureInProgress
    case photoCaptureFailed(String)
    case previewFrameUnavailable
    case configurationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "未获得相机使用权限，请在系统设置中开启。"
        case .noCameraAvailable:
            return "当前设备未检测到可用摄像头。"
        case .sessionNotRunning:
            return "相机预览尚未启动，请稍候重试。"
        case .captureInProgress:
            return "正在拍摄中，请稍候。"
        case .photoCaptureFailed(let reason):
            return "拍照失败：\(reason)"
        case .previewFrameUnavailable:
            return "尚未收到实时预览画面，请稍候重试。"
        case .configurationFailed(let reason):
            return "相机配置失败：\(reason)"
        }
    }
}

/// Complete captured still frame carrying original bytes (ProRAW / Bayer RAW / HEIF),
/// upright preview `CGImage`, EXIF orientation, depth map, semantic mattes, and exact optical telemetry.
public struct CapturedPhoto: Identifiable, @unchecked Sendable {
    public let id: UUID
    public let capturedAt: Date
    public let imageData: Data
    public let isRAW: Bool
    public let isProRAW: Bool
    /// Upright EXIF-oriented preview `CGImage` ready for immediate SwiftUI `UIImage(cgImage:)` display.
    public let previewCGImage: CGImage?
    /// Original EXIF orientation value (`1...8`) extracted from capture metadata.
    public let exifOrientation: Int32
    public let depthDataImage: CIImage?
    public let semanticMasks: SemanticMasks?
    public let telemetry: CameraTelemetry
    public let capabilities: CameraCapabilityProfile
    public let appliedRecipe: ColorRecipe
    public let virtualApertureBlurRadius: Double

    public init(
        id: UUID = UUID(),
        capturedAt: Date = Date(),
        imageData: Data,
        isRAW: Bool,
        isProRAW: Bool,
        previewCGImage: CGImage?,
        exifOrientation: Int32 = 1,
        depthDataImage: CIImage?,
        semanticMasks: SemanticMasks?,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        appliedRecipe: ColorRecipe,
        virtualApertureBlurRadius: Double
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.imageData = imageData
        self.isRAW = isRAW
        self.isProRAW = isProRAW
        self.previewCGImage = previewCGImage
        self.exifOrientation = exifOrientation
        self.depthDataImage = depthDataImage
        self.semanticMasks = semanticMasks
        self.telemetry = telemetry
        self.capabilities = capabilities
        self.appliedRecipe = appliedRecipe
        self.virtualApertureBlurRadius = virtualApertureBlurRadius
    }
}

// MARK: - Thread-Safe Latest Frame Buffer

internal struct SendablePixelBufferBox: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
}

internal final class LatestFrameStore: @unchecked Sendable {
    internal let lock = NSLock()
    internal var pixelBuffer: CVPixelBuffer?

    func store(_ buffer: CVPixelBuffer) {
        lock.lock()
        pixelBuffer = buffer
        lock.unlock()
    }

    func snapshot() -> CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        return pixelBuffer
    }
}

