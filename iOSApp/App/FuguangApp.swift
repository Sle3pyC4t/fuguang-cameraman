import FuguangCore
import SwiftUI

/// 扶光 · AI 私人摄影师 `@main` application entry point.
///
/// Cold-start guarantee (< 0.5s):
/// - Renders `ViewfinderScreen` immediately on launch with zero login, onboarding, or paywall gates.
/// - Hydrates Keychain API credentials (`AppSettings.loadAPIKeyAsync`), SwiftData `ModelContainer`
///   (`FuguangPersistenceStore.initializeAsync`), and silent SideStore release feed check
///   (`AppUpdateChecker.checkForUpdates(silent: true)`) asynchronously in parallel so
///   `AVCaptureSession` reaches first frame at full hardware speed.
@main
@MainActor
public struct FuguangApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var cameraEngine: CameraEngine
    @StateObject private var persistenceStore: FuguangPersistenceStore
    @StateObject private var speechRecognizer: SpeechCommandRecognizer
    @StateObject private var updateChecker: AppUpdateChecker

    // Plain `let` (NOT @StateObject!) so 20–60Hz MotionGuidanceTracker ticks or V4.0 Agent
    // updates NEVER re-evaluate AICameraApp.body!
    private let motionTracker: MotionGuidanceTracker
    private let dockKitController: DockKitGimbalController
    private let voiceDirector: FuguangVoiceDirector
    private let agentViewModel: AgentStudioViewModel
    private let deepSeekClient: DeepSeekClient
    private let directorCoordinator: DirectorRequestCoordinator
    private let photoExporter: PhotoExportActor

    public init() {
        let appSettings = AppSettings()
        FuguangHapticsEngine.shared.isEnabled = appSettings.enableHaptics
        let engine = CameraEngine(gradingEngine: .shared)
        let motion = MotionGuidanceTracker(hapticsEnabled: appSettings.enableHaptics)
        let store = FuguangPersistenceStore()
        let speech = SpeechCommandRecognizer()
        let updater = AppUpdateChecker()
        let client = appSettings.makeDeepSeekClient()
        let coordinator = DirectorRequestCoordinator(client: client)
        let dockKit = DockKitGimbalController()
        let voice = FuguangVoiceDirector(speechRecognizer: speech)
        let agentVM = AgentStudioViewModel(
            cameraEngine: engine,
            dockKit: dockKit,
            voiceDirector: voice,
            motionTracker: motion,
            settings: appSettings,
            deepSeekClient: client,
            photoExporter: .shared,
            persistenceStore: store
        )

        _settings = StateObject(wrappedValue: appSettings)
        _cameraEngine = StateObject(wrappedValue: engine)
        _persistenceStore = StateObject(wrappedValue: store)
        _speechRecognizer = StateObject(wrappedValue: speech)
        _updateChecker = StateObject(wrappedValue: updater)

        self.motionTracker = motion
        self.dockKitController = dockKit
        self.voiceDirector = voice
        self.agentViewModel = agentVM
        self.deepSeekClient = client
        self.directorCoordinator = coordinator
        self.photoExporter = .shared
    }

    public var body: some Scene {
        WindowGroup {
            ViewfinderScreen(
                cameraEngine: cameraEngine,
                motionTracker: motionTracker,
                dockKitController: dockKitController,
                agentViewModel: agentViewModel,
                settings: settings,
                persistenceStore: persistenceStore,
                speechRecognizer: speechRecognizer,
                updateChecker: updateChecker,
                deepSeekClient: deepSeekClient,
                directorCoordinator: directorCoordinator,
                photoExporter: photoExporter
            )
            .task {
                // Start passive DockKit accessory discovery cleanly (zero blocking)
                dockKitController.startMonitoring()
                // Non-blocking parallel hydration of Keychain secrets, SwiftData persistence, and SideStore updates
                async let keyTask: Void = hydrateCredentials()
                async let storeTask: Void = hydratePersistence()
                async let updateTask: Void = updateChecker.checkForUpdates(silent: true)
                _ = await (keyTask, storeTask, updateTask)
            }
        }
    }

    @MainActor
    private func hydrateCredentials() async {
        await settings.loadAPIKeyAsync()
        await settings.syncClient(deepSeekClient)
    }

    @MainActor
    private func hydratePersistence() async {
        await persistenceStore.initializeAsync()
        persistenceStore.rehydrateFilmDNALUTs()
        cameraEngine.setPinnedPresets(
            persistenceStore.pinnedPresets,
            selectedPresetID: cameraEngine.activePresetID
        )
    }
}
