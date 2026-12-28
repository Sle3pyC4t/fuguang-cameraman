@preconcurrency import AVFoundation
@preconcurrency import AVKit
import ImageIO
import LuminaCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

/// V2.3 Zero-Lag Lumina Viewfinder — Apple Native Camera Architecture:
///
/// - **Zero 65Hz Root Storm**: Holds `motionTracker` as a plain non-observed `let` reference so
///   20–60Hz gyro updates NEVER re-evaluate `ViewfinderScreen.body` (only isolated HUD leaves & ~0Hz
///   `AlignmentBadgeModel` observe motion state!).
/// - **Portrait-Lock-Immune Gravity Rotation**: Window stays locked to Portrait (`Info.plist`) so `MTKView`
///   NEVER rebuilds or flashes; `DeviceOrientationModel` (`0Hz` idle) smoothly rotates all icons, pills,
///   HUD arrows/reticle/horizon/telemetry bar, and `16:9` aspect framing by `0° / +90° / -90°` via CoreMotion gravity.
/// - **Hands-Free Auto-Steady Guidance**: Driven by `SteadyHoldDetector` (`0.55s` steady upright trigger,
///   quiet while moving, auto-re-arms on shutter or `>= 22°` scene turn, respects `✕` dismiss cooldown).
/// - **Ironclad Zero-Fake-Green Invariant**: ONLY turns emerald `拍！` when DeepSeek Vision has JUST
///   verified the CURRENT frame and `GuidanceStateMachine.shouldAcceptVerificationPass(decision:)` is `true`
///   (`defects.isEmpty && guidance?.isAligned == true`). Zero timeout/error/round-cap fake greens!
@MainActor
public struct ViewfinderScreen: View {
    @Environment(\.scenePhase) internal var scenePhase

    @ObservedObject public var cameraEngine: CameraEngine
    // Plain non-observed references — eliminate 65Hz motion & Agent studio root re-evaluation storms!
    public let motionTracker: MotionGuidanceTracker
    public let dockKitController: DockKitGimbalController
    public let agentViewModel: AgentStudioViewModel
    // 0Hz-idle gravity orientation model (publishes ONLY on discrete 90° physical turns!)
    @ObservedObject public var orientationModel: DeviceOrientationModel
    @ObservedObject public var settings: AppSettings
    @ObservedObject public var persistenceStore: LuminaPersistenceStore
    @ObservedObject public var speechRecognizer: SpeechCommandRecognizer
    @ObservedObject public var updateChecker: AppUpdateChecker
    public let deepSeekClient: DeepSeekClient
    public let directorCoordinator: DirectorRequestCoordinator
    public let photoExporter: PhotoExportActor

    public enum LuminaCameraMode: String, CaseIterable {
        case freeShoot = "自由拍"
        case aiPhotographer = "AI 摄影师"
    }

    internal enum SelfTimerDuration: Int, CaseIterable {
        case off = 0
        case three = 3
        case ten = 10

        var next: SelfTimerDuration {
            switch self {
            case .off: return .three
            case .three: return .ten
            case .ten: return .off
            }
        }

        var badgeLabel: String? {
            switch self {
            case .off: return nil
            case .three: return "3s"
            case .ten: return "10s"
            }
        }
    }

    // Director, verification & slow-LTE concurrency guards
    @State internal var isAnalyzingDirector: Bool = false
    @State internal var isSlowNetworkAnalyzing: Bool = false
    @State internal var slowNetworkHintTask: Task<Void, Never>?
    @State internal var analysisGeneration: UInt64 = 0
    @State internal var captureSequence: UInt64 = 0
    @State internal var verificationGeneration: UInt64 = 0
    @State internal var verificationRound: Int = 0
    @State internal var verificationTask: Task<Void, Never>?
    @State internal var smartZoomVerifyTask: Task<Void, Never>?
    @State internal var autoSteadyOfflineBackoffUntil: Date?

    // UI feedback, focus/EV & camera essentials state
    @State internal var directorErrorToast: String?
    @State internal var showMissingKeyBanner: Bool = false
    @State internal var missingKeyDismissTask: Task<Void, Never>?
    @State internal var showVoiceCommandOverlay: Bool = false
    @State internal var focusReticlePoint: CGPoint?
    @State internal var focusReticleHideTask: Task<Void, Never>?
    @State internal var isAdjustingExposureDrag: Bool = false
    @State internal var interactiveExposureBias: Float = 0.0
    @State internal var shutterFlashOpacity: Double = 0.0
    @State internal var frontScreenFlashOpacity: Double = 0.0
    @State internal var selfTimer: SelfTimerDuration = .off
    @State internal var countdownRemaining: Int?
    @State internal var countdownTask: Task<Void, Never>?

    // Permission recovery alerts
    @State internal var showPhotosPermissionAlert: Bool = false
    @State internal var showMicPermissionAlert: Bool = false

    // Inline filter intensity, Pro manual strip, V2.4 subject alignment & V3.0 Cinema/HiddenFrame/DNA state
    @State internal var showFilterIntensitySlider: Bool = false
    @State internal var showProApertureStrip: Bool = false
    @State internal var isSubjectSelectionMode: Bool = false
    @State internal var lockedSubject: UserSubjectSelection?
    @State internal var lockedSubjectAnchor: MotionAttitudeSnapshot?
    @State internal var detectedSubjectName: String?
    @State internal var detectedSubjectBox: NormalizedRect?
    @State internal var confirmedSubjectFlashToken: UUID = UUID()
    @State internal var pendingCandidates: [SubjectCandidate] = []
    @State internal var isLiveCinemaLookEnabled: Bool = true
    @State internal var isLiveCinemaLookDismissedForScene: Bool = false
    @State internal var activeCinemaLook: CinemaLookDirective?
    @State internal var activeOpticalIntent: OpticalIntent?
    @State internal var cinemaWhisperText: String?
    @State internal var cinemaWhisperTask: Task<Void, Never>?
    @State internal var activeHiddenFrame: HiddenFrameSuggestion?
    @State internal var appCameraMode: LuminaCameraMode = .freeShoot
    @State internal var dismissedDockKitPrompt: Bool = false

    internal enum ActiveFullScreenCover: Identifiable {
        case darkroom(DarkroomSessionInput)
        case burst

        var id: String {
            switch self {
            case .darkroom(let input): return "darkroom-\(input.id.uuidString)"
            case .burst: return "burst"
            }
        }
    }

    internal enum ActiveModalSheet: String, Identifiable {
        case settings
        case presetLibrary
        case filmDNAExtractor

        var id: String { rawValue }
    }

    // Cached gallery thumbnail (updated ONLY when lastCapturedPhoto.id changes — zero per-frame allocation!)
    @State internal var cachedGalleryThumbnail: UIImage?
    @State internal var latestSavedAsset: (photoID: UUID, localID: String)?
    @State internal var pendingPhotoSave: (photoID: UUID, task: Task<String?, Never>)?
    @State internal var presetLibrarySampleImage: UIImage?
    @State internal var activeCover: ActiveFullScreenCover?
    @State internal var pendingCover: ActiveFullScreenCover?
    @State internal var activeSheet: ActiveModalSheet?
    @State internal var pendingSheet: ActiveModalSheet?
    @State internal var showPhotosPicker: Bool = false
    @State internal var selectedPhotoPickerItem: PhotosPickerItem?

    internal var isPreviewPaused: Bool {
        scenePhase != .active || activeCover != nil
    }

    internal var hasAnyModalSheet: Bool {
        activeSheet != nil || showPhotosPicker
    }

    internal var isUserOnNeutralOrCinemaLook: Bool {
        cameraEngine.activePresetID == nil || cameraEngine.activePresetID == UserPresetDTO.originalPresetID
    }

    internal var isCameraCaptureReady: Bool {
        activeCover == nil
            && !hasAnyModalSheet
            && cameraEngine.isSessionRunning
            && cameraEngine.authorizationStatus == .authorized
    }

    internal var shouldKeepScreenAwake: Bool {
        scenePhase == .active
            && activeCover == nil
            && !hasAnyModalSheet
            && cameraEngine.authorizationStatus == .authorized
            && !cameraEngine.isSessionInterrupted
            && cameraEngine.thermalDegradationLevel < .severe
    }

    internal var shouldAutoSteadyRun: Bool {
        appCameraMode == .freeShoot
            && settings.isAutoGuidanceEnabled
            && settings.hasAPIKey
            && scenePhase == .active
            && activeCover == nil
            && !hasAnyModalSheet
            && cameraEngine.isSessionRunning
            && !cameraEngine.shouldPauseAutoPatrol
            && !cameraEngine.isCapturingPhoto
            && !cameraEngine.isCapturingBurst
            && countdownRemaining == nil
            && !speechRecognizer.isListening
    }

    internal var activeSubjectLabel: String? {
        if let name = detectedSubjectName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let name = lockedSubject?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return nil
    }

    internal var isSubjectInteractionActive: Bool {
        isSubjectSelectionMode || !pendingCandidates.isEmpty
    }

    internal var iconRotationAngle: Angle {
        .degrees(orientationModel.rotationAngleDegrees)
    }

    public init(
        cameraEngine: CameraEngine,
        motionTracker: MotionGuidanceTracker,
        dockKitController: DockKitGimbalController? = nil,
        agentViewModel: AgentStudioViewModel? = nil,
        settings: AppSettings,
        persistenceStore: LuminaPersistenceStore,
        speechRecognizer: SpeechCommandRecognizer,
        updateChecker: AppUpdateChecker = AppUpdateChecker(),
        deepSeekClient: DeepSeekClient,
        directorCoordinator: DirectorRequestCoordinator,
        photoExporter: PhotoExportActor = .shared
    ) {
        self.cameraEngine = cameraEngine
        self.motionTracker = motionTracker
        let resolvedDockKit = dockKitController ?? DockKitGimbalController()
        self.dockKitController = resolvedDockKit
        self.agentViewModel = agentViewModel ?? AgentStudioViewModel(
            cameraEngine: cameraEngine,
            dockKit: resolvedDockKit,
            voiceDirector: LuminaVoiceDirector(speechRecognizer: speechRecognizer),
            motionTracker: motionTracker,
            settings: settings,
            deepSeekClient: deepSeekClient,
            photoExporter: photoExporter,
            persistenceStore: persistenceStore
        )
        self.orientationModel = motionTracker.orientationModel
        self.settings = settings
        self.persistenceStore = persistenceStore
        self.speechRecognizer = speechRecognizer
        self.updateChecker = updateChecker
        self.deepSeekClient = deepSeekClient
        self.directorCoordinator = directorCoordinator
        self.photoExporter = photoExporter
    }

    // MARK: - Staged View Body (Fast Swift Typecheck, Zero Constraint Blowup)

    public var body: some View {
        bodyStage3
            .alert("需要相册保存权限", isPresented: $showPhotosPermissionAlert) {
                Button("去系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("照片已拍摄但无法写入系统相册，请在「设置 → Lumina → 照片」中允许访问。")
            }
            .alert("需要麦克风与语音权限", isPresented: $showMicPermissionAlert) {
                Button("去系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("请在「设置 → Lumina」中开启麦克风和语音识别权限，即可按住说话指挥相机。")
            }
            .sheet(item: $activeSheet, onDismiss: {
                promotePendingSheetIfNeeded()
            }) { sheet in
                switch sheet {
                case .settings:
                    SettingsView(
                        settings: settings,
                        updateChecker: updateChecker,
                        capabilities: cameraEngine.capabilities,
                        deepSeekClient: deepSeekClient
                    )
                case .presetLibrary:
                    PresetLibraryView(
                        presets: persistenceStore.presets,
                        activePresetID: cameraEngine.activePresetID,
                        previewSampleImage: presetLibrarySampleImage,
                        onSelectPreset: { preset in
                            selectFilterPreset(preset)
                        },
                        onTogglePin: { preset in
                            persistenceStore.togglePinPreset(id: preset.id)
                        },
                        onDuplicatePreset: { preset in
                            let copy = UserPresetDTO(
                                name: "\(preset.name) 副本",
                                recipe: preset.recipe,
                                thumbnailData: preset.thumbnailData,
                                isPinnedToViewfinder: false,
                                filmDNA: preset.filmDNA
                            )
                            persistenceStore.savePreset(copy)
                        },
                        onDeletePreset: { preset in
                            if cameraEngine.activePresetID == preset.id {
                                activeCinemaLook = nil
                                activeOpticalIntent = nil
                                showFilterIntensitySlider = false
                                cameraEngine.animateLivePreviewRecipe(
                                    to: .identity,
                                    presetID: UserPresetDTO.originalPresetID,
                                    intensity: 1.0,
                                    duration: 0.25
                                )
                            }
                            persistenceStore.deletePreset(id: preset.id)
                        },
                        onRenamePreset: { preset, newName in
                            var updated = preset
                            updated.name = newName
                            updated.updatedAt = Date()
                            persistenceStore.savePreset(updated)
                        },
                        onOpenFilmDNAExtractor: {
                            openFilmDNAExtractorSheet()
                        }
                    )
                    .presentationDetents([.medium, .large])
                case .filmDNAExtractor:
                    FilmDNAExtractorSheet(
                        settings: settings,
                        persistenceStore: persistenceStore,
                        deepSeekClient: deepSeekClient,
                        samplePreviewImage: presetLibrarySampleImage,
                        onOpenSettings: {
                            presentModalSheet(.settings)
                        },
                        onLoadFilmRoll: { preset in
                            loadNewlyExtractedFilmRoll(preset)
                        }
                    )
                    .presentationDetents([.large])
                }
            }
            .fullScreenCover(item: $activeCover, onDismiss: {
                promotePendingCoverIfNeeded()
            }) { cover in
                switch cover {
                case .darkroom(let input):
                    DarkroomScreen(
                        input: input,
                        settings: settings,
                        updateChecker: updateChecker,
                        capabilities: cameraEngine.capabilities,
                        deepSeekClient: deepSeekClient,
                        photoExporter: photoExporter,
                        speechRecognizer: speechRecognizer,
                        persistenceStore: persistenceStore,
                        burstFrames: cameraEngine.burstBuffer,
                        onOpenBurstPicker: {
                            pendingCover = .burst
                            activeCover = nil
                        },
                        onReplacePhoto: { replacement in
                            pendingCover = .darkroom(replacement)
                            activeCover = nil
                        }
                    )
                case .burst:
                    BurstPickerView(
                        frames: cameraEngine.burstBuffer,
                        settings: settings,
                        deepSeekClient: deepSeekClient,
                        photoExporter: photoExporter,
                        onKeepWinner: { winner, savedLocalID in
                            if let savedLocalID {
                                latestSavedAsset = (photoID: winner.id, localID: savedLocalID)
                            }
                            if let cg = winner.previewCGImage {
                                cachedGalleryThumbnail = UIImage(cgImage: cg)
                            } else if let img = UIImage(data: winner.imageData) {
                                cachedGalleryThumbnail = img
                            }
                            let existing = savedLocalID.flatMap { persistenceStore.fetchProject(phAssetLocalID: $0) }
                            let nextInput = DarkroomSessionInput.fromCapturedPhoto(
                                winner,
                                phAssetLocalID: savedLocalID,
                                existingProject: existing
                            )
                            cameraEngine.clearBurstBuffer()
                            pendingCover = .darkroom(nextInput)
                        },
                        onDiscardAll: {
                            cameraEngine.clearBurstBuffer()
                        }
                    )
                }
            }
    }

    internal var bodyStage1: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // ONE lean Portrait VStack — MTKView NEVER rebuilds or resizes on physical rotation OR V4.0 mode switch!
            VStack(spacing: 0) {
                if appCameraMode == .freeShoot && !cameraEngine.isCameraControlsFullscreen {
                    topBar
                }

                viewfinderCanvas
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.horizontal, 4)

                if !cameraEngine.isCameraControlsFullscreen {
                    if appCameraMode == .freeShoot {
                        bottomControlDeck
                    }
                    cameraModeSwitchStrip
                }
            }

            // Front Retina Screen-Flash illumination overlay
            if frontScreenFlashOpacity > 0.001 {
                Color(red: 1.0, green: 0.97, blue: 0.92)
                    .opacity(frontScreenFlashOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .statusBarHidden(true)
        .preferredColorScheme(.dark)
        .onCameraCaptureEvent(isEnabled: isCameraCaptureReady) { event in
            guard event.phase == .ended else { return }
            if appCameraMode == .aiPhotographer {
                Task { await agentViewModel.togglePauseResume() }
            } else {
                triggerSingleCapture()
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = shouldKeepScreenAwake
            cameraEngine.isSilentAutoRecoveryEnabled = !settings.isProMode
            cameraEngine.setMirrorFrontCameraPhotos(settings.mirrorFrontCameraPhotos)
            cameraEngine.startSession()

            motionTracker.attach(cameraEngine: cameraEngine)
            motionTracker.hapticsEnabled = settings.enableHaptics
            LuminaHapticsEngine.shared.isEnabled = settings.enableHaptics
            motionTracker.isFrontCamera = (cameraEngine.cameraPosition == .front)
            motionTracker.isAutoSteadyEnabled = shouldAutoSteadyRun
            motionTracker.setAutoSteadyPaused(isSubjectInteractionActive)
            motionTracker.onReadyForVisualVerification = {
                triggerVisualVerification()
            }
            motionTracker.onAutoSteadyTrigger = {
                if let backoff = autoSteadyOfflineBackoffUntil, Date() < backoff {
                    return
                }
                Task { await triggerDirectorAnalysis(userIntent: nil, selectedSubject: nil, silentOnMissingKey: true) }
            }
            motionTracker.onPhysicalOrientationChanged = { _ in
                focusReticlePoint = nil
                isAdjustingExposureDrag = false
                activeHiddenFrame = nil
                clearSubjectAlignmentState()
                cancelVerificationAndResetRound()
                cancelInFlightDirectorAnalysis()
            }
            motionTracker.onSubjectAnchorExceededDrift = {
                activeHiddenFrame = nil
                isLiveCinemaLookDismissedForScene = false
                clearSubjectAlignmentState()
            }
            motionTracker.start()

            syncCaptureFormatPreference()
            cameraEngine.setPinnedPresets(
                persistenceStore.pinnedPresets,
                selectedPresetID: cameraEngine.activePresetID
            )
            refreshCachedGalleryThumbnail()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            cancelCountdown()
            missingKeyDismissTask?.cancel()
            focusReticleHideTask?.cancel()
            cinemaWhisperTask?.cancel()
            motionTracker.onReadyForVisualVerification = nil
            motionTracker.onAutoSteadyTrigger = nil
            motionTracker.onPhysicalOrientationChanged = nil
            motionTracker.onSubjectAnchorExceededDrift = nil
            motionTracker.setSubjectDriftAnchor(nil)
            cancelVerificationAndResetRound()
            cancelInFlightDirectorAnalysis()
            motionTracker.stop()
        }
        .onChange(of: shouldKeepScreenAwake) { _, keepAwake in
            UIApplication.shared.isIdleTimerDisabled = keepAwake
        }
        .onChange(of: shouldAutoSteadyRun) { _, canAutoRun in
            motionTracker.isAutoSteadyEnabled = canAutoRun
        }
        .onChange(of: hasAnyModalSheet) { _, hasModal in
            cameraEngine.setAnalysisSuspended(hasModal)
            if hasModal {
                cancelCountdown()
                cancelVerificationAndResetRound()
                cancelInFlightDirectorAnalysis()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if appCameraMode == .aiPhotographer && (phase != .active || activeCover == nil) {
                Task { await agentViewModel.handleScenePhaseChanged(phase) }
            }
            if phase == .active {
                cameraEngine.ensureSessionActive()
                if activeCover == nil {
                    motionTracker.start()
                }
            } else {
                cancelCountdown()
                activeHiddenFrame = nil
                clearSubjectAlignmentState()
                cancelVerificationAndResetRound()
                cancelInFlightDirectorAnalysis()
                motionTracker.clearGuidance()
                motionTracker.stop()
            }
        }
        .onChange(of: appCameraMode) { _, newMode in
            handleCameraModeChanged(newMode)
        }
    }

    internal var bodyStage2: some View {
        bodyStage1
            .onChange(of: isSubjectInteractionActive) { _, paused in
                motionTracker.setAutoSteadyPaused(paused)
            }
            .onChange(of: activeCover != nil) { _, hasCover in
                if hasCover {
                    cancelCountdown()
                    activeHiddenFrame = nil
                    clearSubjectAlignmentState()
                    cancelVerificationAndResetRound()
                    cancelInFlightDirectorAnalysis()
                    motionTracker.clearGuidance()
                    cameraEngine.pauseForOverlay()
                    motionTracker.stop()
                    if appCameraMode == .aiPhotographer {
                        Task { await agentViewModel.handleScenePhaseChanged(.inactive) }
                    }
                } else {
                    cameraEngine.resumeFromOverlay()
                    if scenePhase == .active {
                        motionTracker.start()
                        if appCameraMode == .aiPhotographer {
                            Task { await agentViewModel.handleScenePhaseChanged(.active) }
                        }
                    }
                }
            }
            .onChange(of: cameraEngine.cameraPosition) { _, newPos in
                motionTracker.isFrontCamera = (newPos == .front)
            }
            .onChange(of: cameraEngine.lastCapturedPhoto?.id) { _, _ in
                refreshCachedGalleryThumbnail()
            }
            .onChange(of: settings.mirrorFrontCameraPhotos) { _, mirror in
                cameraEngine.setMirrorFrontCameraPhotos(mirror)
            }
            .onChange(of: persistenceStore.pinnedPresets) { _, updated in
                cameraEngine.setPinnedPresets(updated, selectedPresetID: cameraEngine.activePresetID)
            }
    }

    internal var bodyStage3: some View {
        bodyStage2
            .onChange(of: settings.preferProRAW) { _, _ in
                syncCaptureFormatPreference()
            }
            .onChange(of: settings.isProMode) { _, isPro in
                cameraEngine.isSilentAutoRecoveryEnabled = !isPro
                if !isPro {
                    showProApertureStrip = false
                }
            }
            .onChange(of: settings.enableHaptics) { _, enabled in
                motionTracker.hapticsEnabled = enabled
                LuminaHapticsEngine.shared.isEnabled = enabled
            }
            .onChange(of: settings.hasAPIKey) { _, hasKey in
                if hasKey {
                    showMissingKeyBanner = false
                    autoSteadyOfflineBackoffUntil = nil
                }
            }
            .onChange(of: cameraEngine.capabilities.supportsProRAW) { _, _ in
                syncCaptureFormatPreference()
            }
            .onChange(of: settings.directorMode) { _, newMode in
                if newMode != .autoPatrol {
                    activeHiddenFrame = nil
                    resetLiveCinemaLookIfActive(markDismissedForScene: false)
                    clearSubjectAlignmentState()
                    cancelVerificationAndResetRound()
                    cancelInFlightDirectorAnalysis(resetSession: true)
                    motionTracker.clearGuidance()
                }
            }
            .onChange(of: cameraEngine.activePresetID) { _, newID in
                // Yield Cinema Autopilot cleanly if preset changes externally (e.g. Camera Control wheel)
                if activeCinemaLook != nil, let id = newID, id != UserPresetDTO.originalPresetID {
                    activeCinemaLook = nil
                    cinemaWhisperTask?.cancel()
                    cinemaWhisperText = nil
                }
            }
            .photosPicker(
                isPresented: $showPhotosPicker,
                selection: $selectedPhotoPickerItem,
                matching: .images,
                photoLibrary: .shared()
            )
            .onChange(of: selectedPhotoPickerItem) { _, newItem in
                guard let newItem else { return }
                Task { await openPickedPhotoInDarkroom(newItem) }
            }
    }
    internal func presentModalSheet(_ sheet: ActiveModalSheet) {
        if activeSheet == nil {
            activeSheet = sheet
        } else if activeSheet != sheet {
            pendingSheet = sheet
            activeSheet = nil
        }
    }

    internal func promotePendingSheetIfNeeded() {
        guard activeSheet == nil, let next = pendingSheet else { return }
        pendingSheet = nil
        activeSheet = next
    }
    internal func presentFullScreenCover(_ cover: ActiveFullScreenCover) {
        if activeCover == nil {
            activeCover = cover
        } else {
            pendingCover = cover
            activeCover = nil
        }
    }

    internal func promotePendingCoverIfNeeded() {
        guard activeCover == nil, let next = pendingCover else { return }
        pendingCover = nil
        activeCover = next
    }
}
