import AVFoundation
import Combine
import LuminaCore
import SwiftUI
@preconcurrency import UIKit

// MARK: - Studio ViewModel (Parent-Owned — Survives Darkroom Visits & Background Pauses!)

/// Lightweight `@MainActor` coordinator binding `LuminaAgentRuntime` + `LuminaAgentHardwareBridge`
/// to `AgentStudioView` without owning a duplicate `AVCaptureSession`.
@MainActor
public final class AgentStudioViewModel: ObservableObject {
    public let cameraEngine: CameraEngine
    public let dockKit: DockKitGimbalController
    public let voiceDirector: LuminaVoiceDirector
    public let bridge: LuminaAgentHardwareBridge
    public let runtime: LuminaAgentRuntime
    public let settings: AppSettings
    public let deepSeekClient: DeepSeekClient
    public let photoExporter: PhotoExportActor
    public let persistenceStore: LuminaPersistenceStore

    @Published public private(set) var snapshot: AgentSessionSnapshot = .idle()
    @Published public private(set) var isRearCamera: Bool = true
    @Published public var environmentPolicy: EnvironmentPolicy = .privateStudio {
        didSet {
            bridge.environmentPolicy = environmentPolicy
            var next = snapshot
            next.environmentPolicy = environmentPolicy
            snapshot = next
        }
    }
    @Published public var isSummaryPresented: Bool = false
    @Published public var isPlanSheetExpanded: Bool = false
    @Published public var isListeningForBargeIn: Bool = false
    @Published public var isBlindRearDimmed: Bool = false
    @Published public var showDockKitNFCTip: Bool = false
    @Published public var hasPausedSessionToResume: Bool = false
    @Published public var showMissingKeyAlert: Bool = false

    private var isStudioModeActive: Bool = false
    private var previousPhase: AgentSessionPhase = .idle
    private var blindRearDimTask: Task<Void, Never>?
    private var bargeInTask: Task<Void, Never>?
    private var dockKitTipTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    public init(
        cameraEngine: CameraEngine,
        dockKit: DockKitGimbalController,
        voiceDirector: LuminaVoiceDirector,
        motionTracker: MotionGuidanceTracker,
        settings: AppSettings,
        deepSeekClient: DeepSeekClient,
        photoExporter: PhotoExportActor = .shared,
        persistenceStore: LuminaPersistenceStore
    ) {
        self.cameraEngine = cameraEngine
        self.dockKit = dockKit
        self.voiceDirector = voiceDirector
        self.settings = settings
        self.deepSeekClient = deepSeekClient
        self.photoExporter = photoExporter
        self.persistenceStore = persistenceStore

        let hardwareBridge = LuminaAgentHardwareBridge(
            cameraEngine: cameraEngine,
            dockKit: dockKit,
            voiceDirector: voiceDirector,
            motionTracker: motionTracker,
            photoExporter: photoExporter,
            persistenceStore: persistenceStore
        )
        self.bridge = hardwareBridge
        self.runtime = LuminaAgentRuntime(client: deepSeekClient, bridge: hardwareBridge)
        self.isRearCamera = (cameraEngine.cameraPosition == .back)

        wireCallbacks()
    }

    private func wireCallbacks() {
        bridge.onSnapshot = { [weak self] updated in
            self?.applyRuntimeSnapshot(updated)
        }

        voiceDirector.onRemoteTogglePause = { [weak self] in
            guard let self, self.isStudioModeActive else { return }
            Task { @MainActor in
                await self.togglePauseResume()
            }
        }

        dockKit.onAccessoryCameraFlipPressed = { [weak self] in
            guard let self, self.isStudioModeActive else { return }
            Task { @MainActor in
                await self.flipCamera()
            }
        }

        dockKit.onAccessoryShutterPressed = { [weak self] in
            guard let self, self.isStudioModeActive else { return }
            Task { @MainActor in
                if self.snapshot.isRunning || self.snapshot.phase == .paused {
                    await self.togglePauseResume()
                } else {
                    await self.startShoot(goal: nil, roleOverride: .soloGimbal)
                }
            }
        }

        // Reflect DockKit connect/disconnect live in idle state without polling
        dockKit.$isConnected
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.isStudioModeActive, !self.snapshot.isRunning else { return }
                Task { @MainActor in
                    await self.refreshIdleHardwareContext()
                }
            }
            .store(in: &cancellables)

        // Track cameraPosition alone (0Hz idle — avoids 4Hz CameraEngine.telemetry SwiftUI redraws!)
        cameraEngine.$cameraPosition
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] pos in
                self?.isRearCamera = (pos == .back)
            }
            .store(in: &cancellables)
    }

    // MARK: - Studio Mode Entry / Exit / ScenePhase

    public func enterStudioMode() async {
        guard !isStudioModeActive else { return }
        isStudioModeActive = true
        bridge.environmentPolicy = environmentPolicy
        bridge.enterStudioSession()
        await refreshIdleHardwareContext()
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func exitStudioMode() async {
        guard isStudioModeActive else { return }
        isStudioModeActive = false
        blindRearDimTask?.cancel()
        bargeInTask?.cancel()
        dockKitTipTask?.cancel()
        isListeningForBargeIn = false
        isPlanSheetExpanded = false
        isSummaryPresented = false
        isBlindRearDimmed = false
        hasPausedSessionToResume = false
        showDockKitNFCTip = false
        await runtime.stop()
        await bridge.exitStudioSession()
        await refreshIdleHardwareContext()
    }

    public func handleScenePhaseChanged(_ phase: ScenePhase) async {
        guard isStudioModeActive else { return }
        if phase != .active {
            blindRearDimTask?.cancel()
            bargeInTask?.cancel()
            isListeningForBargeIn = false
            if snapshot.isRunning {
                hasPausedSessionToResume = true
                await runtime.pause()
            }
            voiceDirector.deactivateStudioAudioSession()
        } else {
            bridge.enterStudioSession()
            scheduleBlindRearDimTimerIfNeeded()
        }
    }

    // MARK: - Session Actions

    public func startShoot(goal: String?, roleOverride: ShootingRole? = nil) async {
        guard settings.hasAPIKey else {
            showMissingKeyAlert = true
            return
        }
        await settings.syncClient(deepSeekClient)
        bargeInTask?.cancel()
        isListeningForBargeIn = false
        isPlanSheetExpanded = false
        isSummaryPresented = false
        hasPausedSessionToResume = false
        isBlindRearDimmed = false

        bridge.roleOverride = roleOverride
        bridge.environmentPolicy = environmentPolicy
        bridge.enterStudioSession()
        bridge.refreshThermalProfileForCurrentLens()

        await runtime.startSession(initialGoal: goal)
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func togglePauseResume() async {
        noteUserInteraction()
        if snapshot.isRunning {
            bargeInTask?.cancel()
            isListeningForBargeIn = false
            await runtime.pause()
            hasPausedSessionToResume = true
        } else if snapshot.phase == .paused {
            hasPausedSessionToResume = false
            bridge.enterStudioSession()
            await runtime.resume()
            scheduleBlindRearDimTimerIfNeeded()
        }
    }

    public func resumePausedSession() async {
        noteUserInteraction()
        hasPausedSessionToResume = false
        bridge.enterStudioSession()
        await runtime.resume()
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func triggerBargeInVoice() {
        noteUserInteraction()
        bargeInTask?.cancel()
        voiceDirector.interrupt()

        bargeInTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Pause runtime BEFORE opening mic so runLoop cannot advance and hijack TTS/mic mid-sentence!
            if self.snapshot.isRunning {
                await self.runtime.pause()
                self.hasPausedSessionToResume = true
            }
            guard !Task.isCancelled else { return }

            self.isListeningForBargeIn = true
            defer { self.isListeningForBargeIn = false }

            let result = await self.voiceDirector.listenForReply(
                maxSeconds: 8.0,
                silenceEndpointSeconds: 1.2,
                playChime: true
            )
            guard !Task.isCancelled else { return }
            if let text = result.text, !text.isEmpty {
                self.hasPausedSessionToResume = false
                await self.runtime.injectUserUtterance(text)
            }
        }
    }

    public func sendQuickUtterance(_ text: String) async {
        noteUserInteraction()
        bargeInTask?.cancel()
        isListeningForBargeIn = false
        await runtime.injectUserUtterance(text)
    }

    public func continueRetake(instruction: String? = nil) async {
        noteUserInteraction()
        isSummaryPresented = false
        hasPausedSessionToResume = false
        bridge.enterStudioSession()
        await runtime.continueRetake(instruction: instruction)
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func finishAndResetToIdle() async {
        noteUserInteraction()
        isSummaryPresented = false
        hasPausedSessionToResume = false
        await runtime.stop()
        await refreshIdleHardwareContext()
    }

    public func flipCamera() async {
        noteUserInteraction()
        await bridge.flipCameraForUser()
        await refreshIdleHardwareContext()
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func setPreferredLens(rear: Bool) async {
        noteUserInteraction()
        let desired: AVCaptureDevice.Position = rear ? .back : .front
        guard cameraEngine.cameraPosition != desired else { return }
        await bridge.flipCameraForUser()
        await refreshIdleHardwareContext()
    }

    public func toggleDockKitTipIfUndocked() {
        noteUserInteraction()
        guard !snapshot.actuatorMode.isGimbalConnected else { return }
        withAnimation(.snappy(duration: 0.2)) {
            showDockKitNFCTip.toggle()
        }
        dockKitTipTask?.cancel()
        if showDockKitNFCTip {
            dockKitTipTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 4_500_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    self?.showDockKitNFCTip = false
                }
            }
        }
    }

    public func noteUserInteraction() {
        if isBlindRearDimmed {
            withAnimation(.easeOut(duration: 0.2)) {
                isBlindRearDimmed = false
            }
        }
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func makeDarkroomInput(for shot: CapturedAgentShot) async -> DarkroomSessionInput? {
        if let localID = shot.phAssetLocalID, !localID.isEmpty {
            if let loaded = try? await photoExporter.loadAssetForDarkroom(localIdentifier: localID) {
                let existing = persistenceStore.fetchProject(phAssetLocalID: localID)
                var input = DarkroomSessionInput.fromLoadedAsset(loaded, existingProject: existing)
                if input.initialRecipe.isIdentity && !shot.recipe.isIdentity {
                    input = DarkroomSessionInput(
                        phAssetLocalID: loaded.phAssetLocalID,
                        imageData: loaded.imageData,
                        isRAW: loaded.isRAW,
                        isProRAW: loaded.isRAW,
                        initialRecipe: shot.recipe
                    )
                }
                return input
            }
        }
        if let data = shot.thumbnailData, !data.isEmpty {
            return DarkroomSessionInput(
                phAssetLocalID: shot.phAssetLocalID,
                imageData: data,
                isRAW: false,
                isProRAW: false,
                initialRecipe: shot.recipe
            )
        }
        return nil
    }

    // MARK: - Internal Helpers

    private func applyRuntimeSnapshot(_ updated: AgentSessionSnapshot) {
        let oldPhase = previousPhase
        previousPhase = updated.phase
        snapshot = updated

        // Auto-collapse checklist overlay during active camera moves or shutter capture
        if updated.phase == .capturing || updated.phase == .movingCamera {
            if isPlanSheetExpanded {
                withAnimation(.easeOut(duration: 0.16)) {
                    isPlanSheetExpanded = false
                }
            }
        }

        // Auto-open wrap gallery when the Agent finishes the shoot
        if updated.phase == .finished && oldPhase != .finished && isStudioModeActive {
            isBlindRearDimmed = false
            isSummaryPresented = true
        }

        if !updated.isRunning {
            blindRearDimTask?.cancel()
            isBlindRearDimmed = false
        } else if !oldPhase.isRunning {
            scheduleBlindRearDimTimerIfNeeded()
        }
    }

    private func refreshIdleHardwareContext() async {
        let ctx = await bridge.currentShootingContext()
        isRearCamera = ctx.3
        var next = snapshot
        next.actuatorMode = ctx.0
        next.shootingRole = ctx.1
        next.environmentPolicy = ctx.2
        next.isRearCameraBlindMode = ctx.3 && (ctx.1 == .soloGimbal || ctx.1 == .soloPropped)
        snapshot = next
    }

    private func scheduleBlindRearDimTimerIfNeeded() {
        blindRearDimTask?.cancel()
        guard isStudioModeActive,
              snapshot.isRunning,
              snapshot.isRearCameraBlindMode else {
            isBlindRearDimmed = false
            return
        }
        blindRearDimTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled, let self else { return }
            guard self.isStudioModeActive,
                  self.snapshot.isRunning,
                  self.snapshot.isRearCameraBlindMode else { return }
            withAnimation(.easeInOut(duration: 0.35)) {
                self.isBlindRearDimmed = true
            }
        }
    }
}

// MARK: - In-Place Studio Monitor Overlay (Zero Duplicate AVCaptureSession!)

/// V4.0 In-Place AI Photographer Studio Overlay mounted directly above `ViewfinderScreen`'s
/// persistent `MetalPreviewView`. Adapts seamlessly to `ShootingRole`, `EnvironmentPolicy`,
/// and gravity orientation (`DeviceOrientationModel`).
@MainActor
public struct AgentStudioView: View {
    @ObservedObject public var viewModel: AgentStudioViewModel
    @ObservedObject public var orientationModel: DeviceOrientationModel
    public let onOpenSettings: () -> Void
    public let onOpenDarkroomShot: (CapturedAgentShot) -> Void

    @State private var edgePulse: Bool = false
    @State private var pendingDarkroomShot: CapturedAgentShot?

    private let emerald = Color(red: 0.28, green: 0.90, blue: 0.56)
    private let cyan = Color(red: 0.30, green: 0.84, blue: 0.96)

    public init(
        viewModel: AgentStudioViewModel,
        orientationModel: DeviceOrientationModel,
        onOpenSettings: @escaping () -> Void,
        onOpenDarkroomShot: @escaping (CapturedAgentShot) -> Void
    ) {
        self.viewModel = viewModel
        self.orientationModel = orientationModel
        self.onOpenSettings = onOpenSettings
        self.onOpenDarkroomShot = onOpenDarkroomShot
    }

    public var body: some View {
        let snap = viewModel.snapshot
        GeometryReader { geo in
            let isRotatedLandscape = orientationModel.physicalOrientation != .portrait
            let hudWidth = isRotatedLandscape ? geo.size.height : geo.size.width
            let hudHeight = isRotatedLandscape ? geo.size.width : geo.size.height

            ZStack {
                // 0. Screen Softbox Fill Light OR Far-Field 6pt Ambient Edge Signifier
                ambientEdgeAndFillLayer(snapshot: snap)
                    .allowsHitTesting(false)

                // 1. Gravity-Rotated Studio Monitor Chrome
                ZStack {
                    // Tap-to-dismiss scrim when Shoot Plan checklist is expanded
                    if viewModel.isPlanSheetExpanded {
                        Color.black.opacity(0.35)
                            .ignoresSafeArea()
                            .onTapGesture {
                                withAnimation(.snappy(duration: 0.2)) {
                                    viewModel.isPlanSheetExpanded = false
                                }
                            }
                    }

                    // Center Stage: Countdown / Human-Stand Arrow / Ready Prompt / Waveform
                    centerStageLayer(snapshot: snap)

                    // Top Studio Bar + Adaptive Bottom Console
                    VStack(spacing: 8) {
                        topStudioBar(snapshot: snap)

                        if viewModel.showDockKitNFCTip && !snap.actuatorMode.isGimbalConnected {
                            dockKitNFCTipBanner
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        if viewModel.isPlanSheetExpanded, let plan = snap.shootPlan {
                            ShootPlanChecklistCard(
                                plan: plan,
                                onClose: {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        viewModel.isPlanSheetExpanded = false
                                    }
                                }
                            )
                            .padding(.horizontal, 8)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        if viewModel.hasPausedSessionToResume && snap.phase == .paused {
                            resumePausedBanner
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        if viewModel.showMissingKeyAlert && !viewModel.settings.hasAPIKey {
                            missingAPIKeyBanner
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        Spacer(minLength: 0)

                        bottomStudioConsole(snapshot: snap)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                }
                .frame(width: hudWidth, height: hudHeight)
                .rotationEffect(.degrees(orientationModel.rotationAngleDegrees))
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)

                // 2. Blind Rear 48MP Auto-Dim Battery & Touch Shield
                if viewModel.isBlindRearDimmed && snap.isRunning && snap.isRearCameraBlindMode {
                    blindRearAutoDimShield(snapshot: snap)
                        .transition(.opacity)
                }
            }
        }
        .onAppear {
            edgePulse = false
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                edgePulse = true
            }
        }
        .onDisappear {
            edgePulse = false
        }
        .sheet(isPresented: $viewModel.isSummaryPresented, onDismiss: {
            if let shot = pendingDarkroomShot {
                pendingDarkroomShot = nil
                onOpenDarkroomShot(shot)
            }
        }) {
            AgentShootSummarySheet(
                snapshot: viewModel.snapshot,
                onOpenInDarkroom: { shot in
                    pendingDarkroomShot = shot
                    viewModel.isSummaryPresented = false
                },
                onContinueRetake: { instruction in
                    Task { await viewModel.continueRetake(instruction: instruction) }
                },
                onFinishAndClose: {
                    Task { await viewModel.finishAndResetToIdle() }
                }
            )
            .presentationDetents([.large])
        }
    }

    // MARK: - Layer 0: Ambient Edge Signifier + Front Screen Softbox Ring

    @ViewBuilder
    private func ambientEdgeAndFillLayer(snapshot: AgentSessionSnapshot) -> some View {
        if snapshot.studioLightMode == .screenRing && snapshot.studioLightIntensity > 0.05 {
            let tint: Color = {
                switch snapshot.studioLightWarmth {
                case .warm: return Color(red: 1.0, green: 0.90, blue: 0.74)
                case .neutral: return Color(red: 1.0, green: 0.98, blue: 0.95)
                case .cool: return Color(red: 0.84, green: 0.94, blue: 1.0)
                }
            }()
            let alpha = min(max(snapshot.studioLightIntensity, 0.25), 1.0)
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(tint.opacity(alpha), lineWidth: 28)
                .shadow(color: tint.opacity(alpha * 0.8), radius: 22)
        } else if snapshot.isRunning || viewModel.isListeningForBargeIn {
            let edgeColor: Color = {
                if viewModel.isListeningForBargeIn || snapshot.phase == .listening {
                    return emerald
                }
                switch snapshot.phase {
                case .waitingForUser: return cyan
                case .speaking, .thinking, .scanning, .movingCamera, .capturing: return Color("AccentColor")
                default: return .clear
                }
            }()

            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    edgeColor.opacity(edgePulse ? 0.92 : 0.36),
                    lineWidth: 6.0
                )
                .shadow(color: edgeColor.opacity(edgePulse ? 0.55 : 0.18), radius: 12)
        }
    }

    // MARK: - Top Studio Bar (Clean 44×44 HIG Targets)

    private func topStudioBar(snapshot: AgentSessionSnapshot) -> some View {
        HStack(spacing: 6) {
            // Hardware Actuator Badge (`🔗 Flow 2 Pro` / `固定自拍` / `手持拍`)
            Button {
                viewModel.toggleDockKitTipIfUndocked()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: snapshot.actuatorMode.isGimbalConnected ? "link" : (snapshot.actuatorMode.isStationaryProp ? "iphone.gen3" : "hand.raised.fill"))
                        .font(.system(size: 11, weight: .bold))
                    Text(actuatorCompactTitle(snapshot.actuatorMode))
                        .font(.system(size: 11.5, weight: .bold))
                        .lineLimit(1)
                }
                .foregroundStyle(snapshot.actuatorMode.isGimbalConnected ? .black : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    snapshot.actuatorMode.isGimbalConnected ? emerald : Color.black.opacity(0.72),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        snapshot.actuatorMode.isGimbalConnected ? Color.white.opacity(0.35) : Color("AccentColor").opacity(0.65),
                        lineWidth: 0.9
                    )
                )
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 1-Tap Private Studio / Public Space Toggle
            Button {
                viewModel.noteUserInteraction()
                withAnimation(.snappy(duration: 0.18)) {
                    viewModel.environmentPolicy = (viewModel.environmentPolicy == .privateStudio) ? .publicSpace : .privateStudio
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: viewModel.environmentPolicy == .privateStudio ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(.system(size: 11, weight: .bold))
                    Text(viewModel.environmentPolicy == .privateStudio ? "私密外放" : "公共静音")
                        .font(.system(size: 11, weight: .bold))
                        .lineLimit(1)
                }
                .foregroundStyle(viewModel.environmentPolicy == .privateStudio ? .white : Color("AccentColor"))
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Color.black.opacity(0.72), in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        viewModel.environmentPolicy == .privateStudio ? Color.white.opacity(0.22) : Color("AccentColor").opacity(0.75),
                        lineWidth: 0.9
                    )
                )
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换私密外放与公共静音模式")

            Spacer(minLength: 2)

            // Tappable Shoot Plan Progress Pill (`1/3 窗边侧颜 ▾` / `准备好了`)
            if let plan = snapshot.shootPlan, plan.totalCount > 0 {
                Button {
                    viewModel.noteUserInteraction()
                    withAnimation(.snappy(duration: 0.2)) {
                        viewModel.isPlanSheetExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(plan.progressText)
                            .font(.system(size: 11, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Image(systemName: viewModel.isPlanSheetExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.74), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8))
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            // Flip Camera Button (44×44)
            Button {
                Task { await viewModel.flipCamera() }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.black.opacity(0.68), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换前后镜头")

            // Pause / Resume Button (44×44 when active or paused)
            if snapshot.isRunning || snapshot.phase == .paused {
                Button {
                    Task { await viewModel.togglePauseResume() }
                } label: {
                    Image(systemName: snapshot.phase == .paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(snapshot.phase == .paused ? Color("AccentColor") : .white)
                        .frame(width: 38, height: 38)
                        .background(Color.black.opacity(0.68), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(snapshot.phase == .paused ? "继续拍摄" : "暂停拍摄")
            }
        }
    }

    private func actuatorCompactTitle(_ mode: ActuatorMode) -> String {
        switch mode {
        case .dockKitGimbal(_, _, _, _, let yaw, let pitch, _):
            let name = mode.shortAccessoryName ?? "Flow 2 Pro"
            if abs(yaw) >= 1.5 || abs(pitch) >= 1.5 {
                return "\(name) \(Int(yaw.rounded()))°"
            }
            return name
        case .stationaryProp:
            return "固定自拍"
        case .humanHandheld:
            return "手持拍"
        }
    }

    // MARK: - Center Stage (Countdown / Human-Stand Arrow / Ready Prompt / Waveform)

    @ViewBuilder
    private func centerStageLayer(snapshot: AgentSessionSnapshot) -> some View {
        if let count = snapshot.activeCountdown {
            Text("\(count)")
                .font(.system(size: 120, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.92), radius: 16, y: 4)
                .shadow(color: .black.opacity(0.75), radius: 4, y: 2)
                .allowsHitTesting(false)
                .transition(.scale(scale: 1.25).combined(with: .opacity))
        } else if snapshot.shouldShowHumanMoveArrow, let dir = snapshot.humanMoveDirection {
            humanMoveArrowOverlay(direction: dir, hint: snapshot.humanMoveHint)
                .allowsHitTesting(false)
        } else if snapshot.phase == .waitingForUser {
            Button {
                Task { await viewModel.sendQuickUtterance("好了，继续") }
            } label: {
                VStack(spacing: 8) {
                    Image(systemName: "hand.thumbsup.circle.fill")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(cyan)
                    Text("准备好说「好了」或点这里继续")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(cyan.opacity(0.80), lineWidth: 1.4)
                )
                .shadow(color: .black.opacity(0.65), radius: 12, y: 4)
            }
            .buttonStyle(.plain)
        } else if viewModel.isListeningForBargeIn || snapshot.phase == .listening {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(emerald.opacity(0.22))
                        .frame(width: 78, height: 78)
                        .scaleEffect(edgePulse ? 1.15 : 0.94)
                    Circle()
                        .strokeBorder(emerald, lineWidth: 2.5)
                        .frame(width: 68, height: 68)
                    Image(systemName: "waveform")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(emerald)
                }
                Text("正在听你说…")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.72), in: Capsule())
            }
            .allowsHitTesting(false)
        }
    }

    private func humanMoveArrowOverlay(direction: FramingDirection, hint: String?) -> some View {
        let symbol: String = {
            switch direction {
            case .left: return "arrow.left"
            case .right: return "arrow.right"
            case .up, .tiltUp: return "arrow.up"
            case .down, .tiltDown: return "arrow.down"
            case .closer, .zoomIn: return "plus.magnifyingglass"
            case .back, .zoomOut: return "minus.magnifyingglass"
            case .levelLeft, .levelRight: return "level"
            case .holdStill: return "checkmark"
            }
        }()
        return VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(.black.opacity(0.76))
                    .frame(width: 82, height: 82)
                    .overlay(Circle().strokeBorder(Color("AccentColor"), lineWidth: 2.4))
                Image(systemName: symbol)
                    .font(.system(size: 38, weight: .heavy))
                    .foregroundStyle(Color("AccentColor"))
            }
            Text((hint?.isEmpty == false ? hint : nil) ?? direction.defaultShortLabel)
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.black.opacity(0.80), in: Capsule())
                .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.75), lineWidth: 1.0))
        }
        .shadow(color: .black.opacity(0.65), radius: 10, y: 4)
    }

    // MARK: - Adaptive Bottom Studio Console (Zero-Thinking Idle / 40cm Handheld / 2.5m Solo)

    @ViewBuilder
    private func bottomStudioConsole(snapshot: AgentSessionSnapshot) -> some View {
        if snapshot.phase == .idle || snapshot.phase == .finished || snapshot.phase.isError {
            idleLaunchConsole(snapshot: snapshot)
        } else if snapshot.shootingRole == .handheldPhotographer {
            compactHandheldConsole(snapshot: snapshot)
        } else {
            farFieldSoloConsole(snapshot: snapshot)
        }
    }

    private func idleLaunchConsole(snapshot: AgentSessionSnapshot) -> some View {
        let isRear = viewModel.isRearCamera
        return VStack(spacing: 10) {
            if case .error(let msg) = snapshot.phase, !msg.isEmpty {
                Text(msg)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.84), in: Capsule())
            }

            // Quick Lens Preference (`后置高清盲拍` / `前置看着拍`)
            HStack(spacing: 4) {
                lensPreferenceButton(title: "后置高清盲拍", isSelected: isRear) {
                    Task { await viewModel.setPreferredLens(rear: true) }
                }
                lensPreferenceButton(title: "前置看着拍", isSelected: !isRear) {
                    Task { await viewModel.setPreferredLens(rear: false) }
                }
            }
            .padding(3)
            .background(.black.opacity(0.72), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))

            // 4 Plain-Chinese 1-Tap Scenario Chips (Zero-Thinking Launch!)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    quickStartChip(title: "拍我自己", icon: "person.fill") {
                        let role: ShootingRole = snapshot.actuatorMode.isGimbalConnected ? .soloGimbal : .soloPropped
                        Task { await viewModel.startShoot(goal: "拍我自己，帮我拍几张高级自然的照片", roleOverride: role) }
                    }
                    quickStartChip(title: "帮别人拍", icon: "person.2.fill") {
                        Task { await viewModel.startShoot(goal: "我手里拿着手机帮朋友拍，指挥我怎么移动和让对方怎么摆", roleOverride: .handheldPhotographer) }
                    }
                    quickStartChip(title: "拍美食·宠物", icon: "cup.and.saucer.fill") {
                        Task { await viewModel.startShoot(goal: "帮我拍眼前的美食或宠物，快速出 1 到 2 张最有质感的照片", roleOverride: .handheldPhotographer) }
                    }
                    quickStartChip(title: "你看着拍", icon: "sparkles") {
                        Task { await viewModel.startShoot(goal: "你直接看画面自己定风格和构图，带我拍好看就行", roleOverride: nil) }
                    }
                }
                .padding(.horizontal, 4)
            }

            // Primary Glowing CTA + Optional Existing Selects Button
            HStack(spacing: 8) {
                Button {
                    Task { await viewModel.startShoot(goal: nil, roleOverride: nil) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.headline.weight(.bold))
                        Text("✨ 帮我拍大片")
                            .font(.headline.weight(.heavy))
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 52)
                    .background(
                        LinearGradient(
                            colors: [Color("AccentColor"), Color(red: 0.99, green: 0.80, blue: 0.36)],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .shadow(color: Color("AccentColor").opacity(0.35), radius: 10, y: 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if snapshot.capturedCount > 0 {
                    Button {
                        viewModel.isSummaryPresented = true
                    } label: {
                        Text("成片 (\(snapshot.capturedCount))")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 52)
                            .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.9)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.bottom, 4)
    }

    private func compactHandheldConsole(snapshot: AgentSessionSnapshot) -> some View {
        VStack(spacing: 8) {
            // Compact 40cm-readable subtitle card (keeps viewfinder wide open!)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    phaseBadge(snapshot: snapshot)
                    if let tool = snapshot.lastToolSummary, !tool.isEmpty {
                        Text(tool)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                Text(resolvedSubtitleText(snapshot: snapshot))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.88)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
            .onTapGesture {
                // Prevent accidental palm touches on the back screen during Blind Rear 48MP mode
                if !snapshot.isRearCameraBlindMode {
                    viewModel.triggerBargeInVoice()
                }
            }

            // Compact 2-button action row
            activeActionButtons(snapshot: snapshot, height: 44)
        }
        .padding(.bottom, 2)
    }

    private func farFieldSoloConsole(snapshot: AgentSessionSnapshot) -> some View {
        VStack(spacing: 10) {
            // High-Contrast 2.5m-Readable Studio Subtitle Card (tapping interrupts TTS immediately!)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    phaseBadge(snapshot: snapshot)
                    if let heard = snapshot.latestHeardText, !heard.isEmpty {
                        Text("你：\(heard)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(emerald.opacity(0.92))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                Text(resolvedSubtitleText(snapshot: snapshot))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(3)
                    .minimumScaleFactor(0.78)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color("AccentColor").opacity(0.55), lineWidth: 1.0)
            )
            .shadow(color: .black.opacity(0.60), radius: 10, y: 4)
            .onTapGesture {
                // Prevent accidental palm touches on the back screen during Blind Rear 48MP mode
                if !snapshot.isRearCameraBlindMode {
                    viewModel.triggerBargeInVoice()
                }
            }

            // ONLY 2 Big Bottom Buttons (>=52pt tall) for effortless far-field taps!
            activeActionButtons(snapshot: snapshot, height: 54)
        }
        .padding(.bottom, 4)
    }

    private func activeActionButtons(snapshot: AgentSessionSnapshot, height: CGFloat) -> some View {
        HStack(spacing: 10) {
            Button {
                viewModel.triggerBargeInVoice()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: viewModel.isListeningForBargeIn ? "waveform" : "mic.fill")
                        .font(.subheadline.weight(.bold))
                    Text(viewModel.isListeningForBargeIn ? "正在听…" : "插话 / 喊停")
                        .font(.subheadline.weight(.bold))
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .frame(minHeight: height)
                .background(
                    viewModel.isListeningForBargeIn ? emerald : Color("AccentColor"),
                    in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                viewModel.noteUserInteraction()
                viewModel.isSummaryPresented = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "photo.stack")
                        .font(.subheadline.weight(.semibold))
                    Text("成片 (\(snapshot.capturedCount))")
                        .font(.subheadline.weight(.bold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(minHeight: height)
                .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.9)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Sub-Components & Banners

    private func phaseBadge(snapshot: AgentSessionSnapshot) -> some View {
        let isListen = viewModel.isListeningForBargeIn || snapshot.phase == .listening
        let tint: Color = isListen ? emerald : (snapshot.phase == .waitingForUser ? cyan : Color("AccentColor"))
        return HStack(spacing: 5) {
            if snapshot.phase == .thinking || snapshot.phase == .scanning || snapshot.phase == .movingCamera || snapshot.phase == .capturing {
                ProgressView()
                    .scaleEffect(0.65)
                    .tint(tint)
            } else {
                Circle()
                    .fill(tint)
                    .frame(width: 7, height: 7)
            }
            Text(isListen ? "在听你说" : snapshot.phase.displayLabel)
                .font(.caption2.weight(.bold))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(tint.opacity(0.16), in: Capsule())
    }

    private func resolvedSubtitleText(snapshot: AgentSessionSnapshot) -> String {
        let sub = snapshot.latestSubtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sub.isEmpty { return sub }
        switch snapshot.phase {
        case .scanning: return "别慌，我看看这边的光线和背景…"
        case .movingCamera: return "正在帮你把镜头角度调到位…"
        case .capturing: return "保持这个感觉，马上按快门！"
        case .listening: return "我在听，直接说你想怎么拍…"
        case .paused: return "已暂停，随时点「继续上次拍摄」接着拍。"
        default: return "交给我，正在看画面安排第一张…"
        }
    }

    private func lensPreferenceButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(isSelected ? .black : .white.opacity(0.84))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(isSelected ? Color("AccentColor") : .clear, in: Capsule())
                .frame(minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func quickStartChip(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color("AccentColor"))
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.black.opacity(0.74), in: Capsule())
            .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.45), lineWidth: 0.85))
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var dockKitNFCTipBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "wave.3.right.circle.fill")
                .foregroundStyle(Color("AccentColor"))
            Text("Flow 2 Pro 开机后贴一下手机背面 NFC 即可自动连接")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color("AccentColor").opacity(0.65), lineWidth: 0.9)
        )
    }

    private var resumePausedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "pause.circle.fill")
                .foregroundStyle(Color("AccentColor"))
            Text("上次拍摄已保留（\(viewModel.snapshot.capturedCount) 张）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
            Spacer(minLength: 4)
            Button("继续上次拍摄") {
                Task { await viewModel.resumePausedSession() }
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color("AccentColor"), in: Capsule())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.black.opacity(0.86), in: Capsule())
        .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.65), lineWidth: 0.9))
    }

    private var missingAPIKeyBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.fill")
                .foregroundStyle(Color("AccentColor"))
            Text("请先配置 AI 密钥以开启 AI 摄影师")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
            Spacer(minLength: 4)
            Button("去设置") {
                viewModel.showMissingKeyAlert = false
                onOpenSettings()
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color("AccentColor"), in: Capsule())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.black.opacity(0.86), in: Capsule())
        .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.65), lineWidth: 0.9))
    }

    private func blindRearAutoDimShield(snapshot: AgentSessionSnapshot) -> some View {
        ZStack {
            Color.black.opacity(0.92).ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(Color("AccentColor").opacity(0.75))
                Text("后置高清盲拍省电运行中")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white.opacity(0.85))
                Text(snapshot.phase.displayLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(emerald)
                Text("轻滑屏幕恢复实时预览")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.48))
                    .padding(.top, 8)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { _ in
                    viewModel.noteUserInteraction()
                }
        )
    }
}

// MARK: - Modular Shoot Plan Checklist Overlay Card

@MainActor
private struct ShootPlanChecklistCard: View {
    let plan: ShootPlan
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(plan.missionGoal.isEmpty ? "本次拍摄计划" : plan.missionGoal)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if !plan.roomNotes.isEmpty {
                        Text(plan.roomNotes)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.70))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 6)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.82))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.14), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            VStack(spacing: 6) {
                ForEach(plan.shots) { shot in
                    HStack(alignment: .top, spacing: 8) {
                        Text(shot.status.symbol)
                            .font(.caption)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(shot.title.isEmpty ? "计划画面" : shot.title)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                            if let critique = shot.critique, !critique.isEmpty {
                                Text(critique)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.72))
                                    .lineLimit(1)
                            } else if !shot.directionNote.isEmpty {
                                Text(shot.directionNote)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.64))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(14)
        .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color("AccentColor").opacity(0.55), lineWidth: 0.9)
        )
        .shadow(color: .black.opacity(0.65), radius: 12, y: 4)
    }
}
