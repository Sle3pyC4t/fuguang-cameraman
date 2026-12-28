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


// MARK: - CameraEngine

/// Production `@MainActor` `ObservableObject` camera facade backed by an exclusive serial
/// `camera.session.queue` (`.userInteractive`) for `AVCaptureSession`, a dedicated
/// `camera.video.queue` for 60fps zero-copy Metal preview, and 5fps telemetry/Vision analysis.
///
/// V2 Cinema Autopilot highlights:
/// - Crash-safe `CameraControlManager(sessionQueue:actionQueue:)` sharing `sessionQueue` (P0-1 fix).
/// - Hardware-bounded zoom clamping against `maxAvailableVideoZoomFactor` (P0-2 fix).
/// - Clean overlay/background pause (`pauseForOverlay` / `resumeFromOverlay`) (P0-3 fix).
/// - Silent auto-recovery when ambient light shifts `> 2.5 EV` or after shutter capture (#43).
/// - Live `filterIntensity` (`0...1`) interpolated grading + `recentlyAIAdjustedFields` amber dashboard pulses.
@MainActor
public final class CameraEngine: NSObject, ObservableObject {

    // MARK: - Published Viewfinder & Hardware State

    @Published public internal(set) var authorizationStatus: CameraAuthorizationStatus
    @Published public internal(set) var isSessionRunning: Bool = false
    @Published public internal(set) var isSessionInterrupted: Bool = false
    @Published public internal(set) var interruptionMessage: String?
    @Published public internal(set) var isCapturingPhoto: Bool = false
    @Published public internal(set) var isCapturingBurst: Bool = false
    @Published public internal(set) var cameraPosition: AVCaptureDevice.Position = .back
    /// Current physical gravity orientation (`portrait` / `landscapeLeft` / `landscapeRight`) used for
    /// photo capture EXIF fallback, `16:9` export orientation, and upright AI frame rotation.
    /// Deliberately non-`@Published` (UI icons observe `DeviceOrientationModel` instead) and zero-reconfig.
    public internal(set) var physicalOrientation: CameraInterfaceOrientation = .portrait
    /// Backwards-compatible alias for `physicalOrientation`.
    public var interfaceOrientation: CameraInterfaceOrientation { physicalOrientation }

    /// Live hardware capability profile probed dynamically from the active camera/lens.
    @Published public internal(set) var capabilities: CameraCapabilityProfile = .iPhone16Main
    /// Live optical, exposure, WB, focus, and luminance clipping telemetry (4Hz throttled).
    @Published public internal(set) var telemetry: CameraTelemetry = .neutral
    /// Latest 5fps downsampled histogram statistics from `HistogramAnalyzer` (non-`@Published`: zero idle SwiftUI churn).
    public internal(set) var histogramStats: HistogramStats = .empty

    /// Active exposure mode driven by user or AI Director.
    @Published public internal(set) var activeExposureMode: ExposurePriorityMode = .autoWithBias
    /// True when the user explicitly locked AE/AF via long-press on the viewfinder.
    @Published public internal(set) var isAEAFUserLocked: Bool = false
    /// True when AI Autopilot or manual exposure/WB/aperture overrides are currently active.
    @Published public internal(set) var isHardwareLockedByAI: Bool = false
    /// Most recently applied solved hardware plan (for diagnostics & HUD).
    @Published public internal(set) var lastSolvedPlan: SolvedHardwarePlan?
    /// Telemetry fields adjusted by AI within the last 1.2s (drives warm Leica amber dashboard pulse).
    @Published public internal(set) var recentlyAIAdjustedFields: Set<TelemetryHighlightField> = []
    /// Legacy ambient-shift flag (kept for Pro mode diagnostics; Consumer mode auto-recovers silently).
    @Published public internal(set) var isAmbientLightChangedWarning: Bool = false
    /// When `true` (default Consumer Autopilot mode), ambient shifts > 2.5 EV and post-shutter state
    /// automatically glide back to continuous AE/AWB without nagging the user.
    @Published public var isSilentAutoRecoveryEnabled: Bool = true

    /// When `true` (default), front-camera saved photos match the mirrored selfie viewfinder preview.
    @Published public var mirrorFrontCameraPhotos: Bool = true {
        didSet {
            guard mirrorFrontCameraPhotos != oldValue else { return }
            syncMirrorFrontCameraPhotosToSessionQueue(mirrorFrontCameraPhotos)
        }
    }
    /// Flash mode for still photo captures (`auto`, `on`, `off`; supports rear LED and front screen flash).
    @Published public internal(set) var flashMode: CameraFlashMode = .auto
    /// True when the active camera supports `.on` or `.auto` flash (LED or Retina screen flash).
    @Published public internal(set) var isFlashSupported: Bool = true
    /// Live framing aspect ratio (`4:3` native sensor, `16:9` widescreen, `1:1` square).
    @Published public internal(set) var captureAspectRatio: CaptureAspectRatio = .ratio4x3

    /// Requested capture photo format (HEIF / Bayer RAW / Apple ProRAW).
    @Published public internal(set) var captureFormat: CapturePhotoFormat = .heif
    /// Truthful active capture format supported at the current lens & zoom (P1-8 fix).
    @Published public internal(set) var effectiveCaptureFormat: CapturePhotoFormat = .heif
    /// Active base real-time color grading recipe (at 100% strength).
    @Published public internal(set) var activeRecipe: ColorRecipe = .identity
    /// Active live filter strength (`0.0 ... 1.0`, default `1.0`).
    @Published public internal(set) var filterIntensity: Double = 1.0
    /// Currently selected preset ID synchronized with viewfinder strip & Camera Control.
    @Published public internal(set) var activePresetID: UUID?
    /// Virtual depth/mask bokeh radius routed by `ExposureSolver` on fixed-aperture lenses.
    @Published public internal(set) var virtualApertureBlurRadius: Double = 0.0

    /// Current thermal state and automatic degradation flags.
    @Published public internal(set) var thermalState: ProcessInfo.ThermalState
    @Published public internal(set) var thermalDegradationLevel: ThermalDegradationLevel
    @Published public internal(set) var shouldPauseAutoPatrol: Bool = false
    @Published public internal(set) var isPreviewGradingSuspended: Bool = false

    /// True while Camera Control fullscreen overlay is displayed (viewfinder hides overlapping HUD chrome).
    @Published public internal(set) var isCameraControlsFullscreen: Bool = false

    /// Most recently captured photo and multi-shot burst buffer.
    @Published public internal(set) var lastCapturedPhoto: CapturedPhoto?
    @Published public internal(set) var burstBuffer: [CapturedPhoto] = []
    @Published public internal(set) var lastErrorMessage: String?

    // MARK: - Exposed Subsystems

    public let gradingEngine: GradingEngine
    public let previewRenderer: MetalPreviewRenderer
    public let histogramAnalyzer: HistogramAnalyzer
    public let visionMaskEngine: VisionMaskEngine
    public let cameraControlManager: CameraControlManager

    // MARK: - Private Serial Queues & AVFoundation State

    internal let sessionQueue = DispatchQueue(
        label: "com.fuguang.cameraman.session.queue",
        qos: .userInteractive
    )
    internal let videoQueue = DispatchQueue(
        label: "com.fuguang.cameraman.video.queue",
        qos: .userInteractive
    )
    internal let analysisQueue = DispatchQueue(
        label: "com.fuguang.cameraman.analysis.queue",
        qos: .utility
    )

    internal nonisolated let session = AVCaptureSession()
    internal nonisolated let videoOutput = AVCaptureVideoDataOutput()
    internal nonisolated let photoOutput = AVCapturePhotoOutput()

    // Session-queue confined hardware references.
    internal nonisolated(unsafe) var activeDevice: AVCaptureDevice?
    internal nonisolated(unsafe) var activeVideoInput: AVCaptureDeviceInput?
    internal nonisolated(unsafe) var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    internal nonisolated(unsafe) var isSessionConfigured = false
    internal nonisolated(unsafe) var isPausedForOverlay = false
    internal nonisolated(unsafe) var cachedPinnedPresets: [UserPresetDTO] = UserPresetDTO.builtInPresets
    internal nonisolated(unsafe) var cachedSelectedPresetID: UUID? = UserPresetDTO.originalPresetID
    internal nonisolated(unsafe) var cachedCaptureFormat: CapturePhotoFormat = .heif
    internal nonisolated(unsafe) var cachedRecipe: ColorRecipe = .identity
    internal nonisolated(unsafe) var cachedVirtualBlurRadius: Double = 0.0
    internal nonisolated(unsafe) var cachedCameraPosition: AVCaptureDevice.Position = .back
    internal nonisolated(unsafe) var cachedAEAFUserLocked: Bool = false
    internal nonisolated(unsafe) var cachedMirrorFrontPhotos: Bool = true
    internal nonisolated(unsafe) var cachedFlashMode: CameraFlashMode = .auto
    internal nonisolated(unsafe) var cachedCaptureAspectRatio: CaptureAspectRatio = .ratio4x3
    internal nonisolated(unsafe) var inFlightPhotoCaptures: [Int64: PhotoCaptureDelegateAdapter] = [:]
    internal nonisolated(unsafe) var kvoObservations: [NSKeyValueObservation] = []

    // Lock-protected state shared across sessionQueue, KVO callbacks, and analysisQueue (P1-7 fix).
    internal let telemetryLock = NSLock()
    internal nonisolated(unsafe) var protectedPhysicalOrientation: CameraInterfaceOrientation = .portrait
    internal nonisolated(unsafe) var protectedCapabilities: CameraCapabilityProfile = .iPhone16Main
    internal nonisolated(unsafe) var protectedMainCameraRawZoomFactor: Double = 1.0
    internal nonisolated(unsafe) var latestTelemetry: CameraTelemetry = .neutral
    internal nonisolated(unsafe) var latestHistogram: HistogramStats = .empty
    internal nonisolated(unsafe) var lastTelemetryPublishTime: TimeInterval = 0
    internal nonisolated(unsafe) var lockedBaselineMeanLuma: Float?
    internal nonisolated(unsafe) var lockedIsManualExposure: Bool = false

    // Single-slot gesture coalescing for 60–120Hz EV drag & pinch zoom so sessionQueue never backs up (#137).
    internal let gestureCoalesceLock = NSLock()
    internal nonisolated(unsafe) var pendingExposureBias: Float?
    internal nonisolated(unsafe) var isExposureBiasFlushScheduled: Bool = false
    internal nonisolated(unsafe) var pendingPinchScaleProduct: Double = 1.0
    internal nonisolated(unsafe) var isPinchZoomFlushScheduled: Bool = false

    internal let analysisLock = NSLock()
    internal nonisolated(unsafe) var lastAnalysisTimestamp: TimeInterval = 0
    internal nonisolated(unsafe) var isAnalysisInFlight: Bool = false
    internal nonisolated(unsafe) var currentThermalTier: ThermalDegradationLevel = .none
    internal nonisolated(unsafe) var shouldRunLiveMasks: Bool = false
    internal nonisolated(unsafe) var isAppActiveForAnalysis: Bool = true
    internal nonisolated(unsafe) var isAnalysisSuspendedFlag: Bool = false
    internal nonisolated(unsafe) var isStudioThermalProfileActive: Bool = false
    internal nonisolated(unsafe) var studioTargetFPS: Int = 60

    /// Smooth 4Hz UI publish throttle matching SwiftUI `.numericText()` cadence (prevents digit overlap smear).
    internal nonisolated static let telemetryPublishIntervalSeconds: TimeInterval = 0.25

    internal let latestFrameStore = LatestFrameStore()
    internal nonisolated(unsafe) var notificationTokens: [NSObjectProtocol] = []
    internal nonisolated(unsafe) var highlightClearTask: Task<Void, Never>?
    internal var lastSilentRecoveryTimestamp: TimeInterval = 0
    internal var latestCaptureSequence: UInt64 = 0
    internal var latestCommittedCaptureSequence: UInt64 = 0
    internal var hasPrewarmedLUTs: Bool = false

    // MARK: - Initialization & Teardown

    public init(gradingEngine: GradingEngine = .shared) {
        self.gradingEngine = gradingEngine
        self.previewRenderer = MetalPreviewRenderer(gradingEngine: gradingEngine)
        self.histogramAnalyzer = HistogramAnalyzer(ciContext: gradingEngine.context)
        self.visionMaskEngine = VisionMaskEngine(ciContext: gradingEngine.context)
        // P0-1 fix: share `sessionQueue` as `actionQueue` so AVCaptureIndexPicker.selectedIndex
        // mutations and session control configuration are strictly serialized on ONE queue!
        self.cameraControlManager = CameraControlManager(
            sessionQueue: sessionQueue,
            actionQueue: sessionQueue
        )

        let initialAuth = CameraAuthorizationStatus(
            avStatus: AVCaptureDevice.authorizationStatus(for: .video)
        )
        self.authorizationStatus = initialAuth

        let initialThermal = ProcessInfo.processInfo.thermalState
        let initialTier = ThermalDegradationLevel(thermalState: initialThermal)
        self.thermalState = initialThermal
        self.thermalDegradationLevel = initialTier
        self.shouldPauseAutoPatrol = initialTier >= .moderate
        self.isPreviewGradingSuspended = initialTier >= .severe
        self.currentThermalTier = initialTier

        super.init()

        self.activePresetID = UserPresetDTO.originalPresetID
        configureControlManagerCallbacks()
        registerSystemNotifications()
        previewRenderer.updateGradingSuspended(isPreviewGradingSuspended)
    }

    deinit {
        highlightClearTask?.cancel()
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        for observation in kvoObservations {
            observation.invalidate()
        }
    }

    // MARK: - Session Lifecycle (< 0.5s Cold Start)

    /// Authorizes camera access (if needed), configures `AVCaptureSession`, and starts streaming immediately
    /// on the exclusive `.userInteractive` `sessionQueue` without blocking `@MainActor`.
    public func startSession() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        authorizationStatus = CameraAuthorizationStatus(avStatus: status)

        switch status {
        case .authorized:
            previewRenderer.setExternallyPaused(false)
            configureAndStartOnSessionQueue()
            prewarmBuiltInLUTsOnce()
        case .notDetermined:
            Task { [weak self] in
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                guard let self = self else { return }
                self.authorizationStatus = granted ? .authorized : .denied
                if granted {
                    self.previewRenderer.setExternallyPaused(false)
                    self.configureAndStartOnSessionQueue()
                    self.prewarmBuiltInLUTsOnce()
                }
            }
        case .denied, .restricted:
            lastErrorMessage = CameraEngineError.unauthorized.localizedDescription
        @unknown default:
            authorizationStatus = .denied
        }
    }

    internal func prewarmBuiltInLUTsOnce() {
        guard !hasPrewarmedLUTs else { return }
        hasPrewarmedLUTs = true
        let engine = gradingEngine
        Task.detached(priority: .utility) {
            engine.prewarmBuiltInLUTs()
        }
    }

    /// Stops `AVCaptureSession` cleanly on `sessionQueue`.
    public func stopSession() {
        previewRenderer.setExternallyPaused(true)
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            Task { @MainActor [weak self] in
                self?.isSessionRunning = false
            }
        }
    }

    /// Pauses live camera streaming and Metal rendering while a full-screen cover
    /// (`DarkroomScreen` / `BurstPickerView`) occupies the display (P0-3 fix).
    public func pauseForOverlay() {
        previewRenderer.setExternallyPaused(true)
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.isPausedForOverlay = true
            if self.session.isRunning {
                self.session.stopRunning()
            }
            Task { @MainActor [weak self] in
                self?.isSessionRunning = false
            }
        }
    }

    /// Resumes live camera streaming and Metal rendering once a full-screen cover dismisses (P0-3 fix).
    public func resumeFromOverlay() {
        previewRenderer.setExternallyPaused(false)
        guard authorizationStatus == .authorized else { return }
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.isPausedForOverlay = false
            if self.isSessionConfigured && !self.session.isRunning {
                self.session.startRunning()
            } else if !self.isSessionConfigured {
                if self.configureSessionOnSessionQueue(position: self.cachedCameraPosition) {
                    self.session.startRunning()
                }
            }
            let running = self.session.isRunning
            Task { @MainActor [weak self] in
                self?.isSessionRunning = running
            }
        }
    }

    /// Re-validates camera permission and ensures the capture session & preview renderer are running
    /// when returning to `.active` (e.g., from Settings, Control Center, or another app) (#109 P0-8).
    public func ensureSessionActive() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        authorizationStatus = CameraAuthorizationStatus(avStatus: status)

        analysisLock.lock()
        isAppActiveForAnalysis = true
        analysisLock.unlock()

        guard status == .authorized else {
            isSessionRunning = false
            return
        }

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            guard !self.isPausedForOverlay else { return }

            Task { @MainActor [weak self] in
                self?.previewRenderer.setExternallyPaused(false)
            }

            if !self.isSessionConfigured {
                let configured = self.configureSessionOnSessionQueue(position: self.cachedCameraPosition)
                guard configured else { return }
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            let running = self.session.isRunning
            Task { @MainActor [weak self] in
                self?.isSessionRunning = running
                if running {
                    self?.isSessionInterrupted = false
                    self?.interruptionMessage = nil
                }
            }
        }
    }

    /// Suspends or resumes background 5fps GPU histogram & Vision mask analysis (e.g., while modal sheets are open) (#109 P1-17, #112 P0-B).
    public func setAnalysisSuspended(_ suspended: Bool) {
        analysisLock.lock()
        isAnalysisSuspendedFlag = suspended
        analysisLock.unlock()

        if suspended {
            previewRenderer.updateMasks(nil)
        }
    }


    /// Configures V4.0 Agent Studio thermal & power cadence (`30` normal Studio, `15` Blind Rear 48MP
    /// or `.serious` thermal, `60` to exit Studio and restore full Viewfinder cadence).
    public func setStudioPowerProfile(fps: Int) {
        let requested = min(max(fps, 15), 60)
        let enteringStudio = (requested < 60)
        let effectiveFPS: Int
        if enteringStudio && thermalDegradationLevel >= .moderate {
            effectiveFPS = min(requested, 15)
        } else {
            effectiveFPS = requested
        }

        analysisLock.lock()
        isStudioThermalProfileActive = enteringStudio
        studioTargetFPS = effectiveFPS
        analysisLock.unlock()

        previewRenderer.updateTargetFPS(effectiveFPS)
        updateLiveMaskDemand()
    }

    /// Updates physical gravity orientation (`portrait` / `landscapeLeft` / `landscapeRight`) with ZERO
    /// `AVCaptureSession` reconfiguration (`videoOutput` remains permanently locked at `90°` Portrait for
    /// zero black-flash and Portrait-Lock immunity). Used for photo EXIF fallback, `16:9` export crop,
    /// and upright AI Vision frame rotation.
    public func updatePhysicalOrientation(_ orientation: CameraInterfaceOrientation) {
        guard orientation != physicalOrientation else { return }
        physicalOrientation = orientation
        telemetryLock.lock()
        protectedPhysicalOrientation = orientation
        telemetryLock.unlock()
    }

    /// Backwards-compatible alias forwarding to lock-free `updatePhysicalOrientation(_:)`.
    public func updateInterfaceOrientation(_ orientation: CameraInterfaceOrientation) {
        updatePhysicalOrientation(orientation)
    }


    // MARK: - Thread-Safe Protected Telemetry Accessors (P1-7 Fix)

    internal nonisolated func getPhysicalOrientation() -> CameraInterfaceOrientation {
        telemetryLock.lock()
        defer { telemetryLock.unlock() }
        return protectedPhysicalOrientation
    }

    internal nonisolated func getCachedCapabilities() -> CameraCapabilityProfile {
        telemetryLock.lock()
        defer { telemetryLock.unlock() }
        return protectedCapabilities
    }

    internal nonisolated func setCachedCapabilities(_ caps: CameraCapabilityProfile) {
        telemetryLock.lock()
        protectedCapabilities = caps
        telemetryLock.unlock()
    }

    internal nonisolated func getMainCameraRawZoomFactor() -> Double {
        telemetryLock.lock()
        defer { telemetryLock.unlock() }
        return protectedMainCameraRawZoomFactor
    }

    internal nonisolated func setMainCameraRawZoomFactor(_ zoom: Double) {
        telemetryLock.lock()
        protectedMainCameraRawZoomFactor = max(zoom, 1.0)
        telemetryLock.unlock()
    }


    // MARK: - Control Manager, Thermal & Interruption Coordination

    internal func configureControlManagerCallbacks() {
        cameraControlManager.onApertureStopSelected = { [weak self] stop in
            Task { @MainActor [weak self] in
                self?.setPhysicalAperture(stop)
            }
        }
        cameraControlManager.onPresetSelected = { [weak self] preset in
            Task { @MainActor [weak self] in
                self?.applyPreset(preset)
            }
        }
        cameraControlManager.onFullscreenAppearanceChanged = { [weak self] isFullscreen in
            Task { @MainActor [weak self] in
                self?.isCameraControlsFullscreen = isFullscreen
            }
        }
    }

    internal func registerSystemNotifications() {
        let center = NotificationCenter.default

        let thermalToken = center.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleThermalStateChange(ProcessInfo.processInfo.thermalState)
            }
        }

        let interruptedToken = center.addObserver(
            forName: NSNotification.Name.AVCaptureSessionWasInterrupted,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let reasonRaw = notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            let reason = reasonRaw.flatMap { AVCaptureSession.InterruptionReason(rawValue: $0) }
            Task { @MainActor [weak self] in
                self?.handleSessionInterrupted(reason: reason)
            }
        }

        let endedToken = center.addObserver(
            forName: NSNotification.Name.AVCaptureSessionInterruptionEnded,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isSessionInterrupted = false
                self?.interruptionMessage = nil
                self?.restartSessionIfNeeded()
            }
        }

        let runtimeErrorToken = center.addObserver(
            forName: NSNotification.Name.AVCaptureSessionRuntimeError,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError
            Task { @MainActor [weak self] in
                self?.handleSessionRuntimeError(error)
            }
        }

        #if os(iOS)
        let subjectAreaDidChangeName = AVCaptureDevice.subjectAreaDidChangeNotification
        #else
        let subjectAreaDidChangeName = Notification.Name("AVCaptureDeviceSubjectAreaDidChangeNotification")
        #endif
        let subjectAreaToken = center.addObserver(
            forName: subjectAreaDidChangeName,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self = self else { return }
            self.sessionQueue.async { [weak self] in
                guard let self = self, !self.cachedAEAFUserLocked else { return }
                self.telemetryLock.lock()
                let manualExp = self.lockedIsManualExposure
                self.telemetryLock.unlock()
                self.resetFocusAndExposureToContinuousAutoOnSessionQueue(
                    resetFocus: true,
                    resetExposure: !manualExp
                )
            }
        }

        #if canImport(UIKit)
        let willResignName = UIApplication.willResignActiveNotification
        let didBackgroundName = UIApplication.didEnterBackgroundNotification
        let didBecomeActiveName = UIApplication.didBecomeActiveNotification
        #else
        let willResignName = Notification.Name("UIApplicationWillResignActiveNotification")
        let didBackgroundName = Notification.Name("UIApplicationDidEnterBackgroundNotification")
        let didBecomeActiveName = Notification.Name("UIApplicationDidBecomeActiveNotification")
        #endif

        let willResignToken = center.addObserver(
            forName: willResignName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.analysisLock.lock()
            self.isAppActiveForAnalysis = false
            self.analysisLock.unlock()
        }

        let didBackgroundToken = center.addObserver(
            forName: didBackgroundName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.analysisLock.lock()
            self.isAppActiveForAnalysis = false
            self.analysisLock.unlock()
        }

        let didBecomeActiveToken = center.addObserver(
            forName: didBecomeActiveName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.analysisLock.lock()
            self.isAppActiveForAnalysis = true
            self.analysisLock.unlock()
        }

        notificationTokens = [
            thermalToken,
            interruptedToken,
            endedToken,
            runtimeErrorToken,
            subjectAreaToken,
            willResignToken,
            didBackgroundToken,
            didBecomeActiveToken
        ]
    }

    internal func handleThermalStateChange(_ state: ProcessInfo.ThermalState) {
        let tier = ThermalDegradationLevel(thermalState: state)
        thermalState = state
        thermalDegradationLevel = tier
        shouldPauseAutoPatrol = tier >= .moderate
        isPreviewGradingSuspended = tier >= .severe

        analysisLock.lock()
        currentThermalTier = tier
        let studioActive = isStudioThermalProfileActive
        let currentStudioFPS = studioTargetFPS
        analysisLock.unlock()

        if studioActive && tier >= .moderate {
            previewRenderer.updateTargetFPS(min(currentStudioFPS, 15))
        }
        previewRenderer.updateGradingSuspended(isPreviewGradingSuspended)
        previewRenderer.updateVirtualApertureBlurRadius(tier >= .moderate ? 0.0 : virtualApertureBlurRadius)
        if tier >= .moderate {
            previewRenderer.updateMasks(nil)
        }
        updateLiveMaskDemand()
    }

    internal func handleSessionInterrupted(reason: AVCaptureSession.InterruptionReason?) {
        isSessionInterrupted = true
        switch reason {
        case .audioDeviceInUseByAnotherClient, .videoDeviceInUseByAnotherClient:
            interruptionMessage = "摄像头当前正被其他应用占用"
        case .videoDeviceNotAvailableWithMultipleForegroundApps:
            interruptionMessage = "分屏模式下暂停相机预览"
        case .videoDeviceNotAvailableDueToSystemPressure:
            interruptionMessage = "设备温度较高，暂时暂停相机"
        case .videoDeviceNotAvailableInBackground:
            interruptionMessage = "应用已切到后台"
        default:
            interruptionMessage = "相机预览暂时中断，恢复后将继续"
        }
    }

    internal func handleSessionRuntimeError(_ error: AVError?) {
        if let error = error {
            lastErrorMessage = "相机会话异常：\(error.localizedDescription)"
        }
        // P0-8 fix: on mediaServicesWereReset, rebuild AVCaptureSession inputs/outputs from scratch.
        #if os(iOS)
        let isMediaServicesReset = (error?.code == .mediaServicesWereReset)
        #else
        let isMediaServicesReset = (error?.errorCode == -11819)
        #endif
        if isMediaServicesReset {
            sessionQueue.async { [weak self] in
                guard let self = self else { return }
                self.detachKVOObservers()
                self.isSessionConfigured = false
                guard !self.isPausedForOverlay else { return }
                if self.configureSessionOnSessionQueue(position: self.cachedCameraPosition) {
                    self.session.startRunning()
                }
                let running = self.session.isRunning
                Task { @MainActor [weak self] in
                    self?.isSessionRunning = running
                    if running {
                        self?.isSessionInterrupted = false
                        self?.interruptionMessage = nil
                    }
                }
            }
            return
        }
        restartSessionIfNeeded()
    }

    internal func restartSessionIfNeeded() {
        sessionQueue.async { [weak self] in
            guard let self = self, self.isSessionConfigured, !self.isPausedForOverlay else { return }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            let running = self.session.isRunning
            Task { @MainActor [weak self] in
                self?.isSessionRunning = running
            }
        }
    }

    internal nonisolated func publishErrorOnMain(_ message: String) {
        Task { @MainActor [weak self] in
            self?.lastErrorMessage = message
        }
    }
}
