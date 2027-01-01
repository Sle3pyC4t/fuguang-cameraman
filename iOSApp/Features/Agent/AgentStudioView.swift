import FuguangCore
import SwiftUI
@preconcurrency import UIKit

// MARK: - V5.2 Commercial Apple-Craft In-Place Studio Monitor Overlay

/// In-Place AI Photographer Studio Overlay mounted directly above `ViewfinderScreen`'s
/// persistent `MetalPreviewView` (zero duplicate `AVCaptureSession`, 0Hz parent redraws).
@MainActor
public struct AgentStudioView: View {
    @ObservedObject public var viewModel: AgentStudioViewModel
    @ObservedObject public var orientationModel: DeviceOrientationModel
    public let onOpenSettings: () -> Void
    public let onOpenDarkroomShot: (CapturedAgentShot, ColorRecipe?, Bool) -> Void

    @State private var pendingDarkroomRequest: (shot: CapturedAgentShot, customRecipe: ColorRecipe?, autoLaunchContactSheet: Bool)?

    internal let opticalJade = FuguangColor.opticalJade
    internal let cyan = Color(red: 0.36, green: 0.80, blue: 0.92)

    public init(
        viewModel: AgentStudioViewModel,
        orientationModel: DeviceOrientationModel,
        onOpenSettings: @escaping () -> Void,
        onOpenDarkroomShot: @escaping (CapturedAgentShot, ColorRecipe?, Bool) -> Void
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
                // 0. Intentional Screen Softbox Fill Light ONLY (6pt neon border permanently removed!)
                screenSoftboxFillLayer(snapshot: snap)
                    .allowsHitTesting(false)

                // 0.5 Apple-Camera 90ms Pure-Black Curtain Shutter Blink (100% legible over white ceilings!)
                if viewModel.shutterFlashOpacity > 0.001 {
                    Color.black
                        .opacity(viewModel.shutterFlashOpacity)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }

                // 1. Gravity-Rotated Studio Monitor Chrome
                ZStack {
                    if viewModel.isPlanSheetExpanded {
                        Color.black.opacity(0.35)
                            .ignoresSafeArea()
                            .onTapGesture {
                                withAnimation(.snappy(duration: 0.2)) {
                                    viewModel.isPlanSheetExpanded = false
                                }
                            }
                    }

                    // Center Stage: Countdown / Human-Stand Arrow / Ready Prompt
                    centerStageLayer(snapshot: snap)

                    // Top Studio Bar + Live Action Toast + Polaroid Pop-In + Adaptive Bottom Console
                    VStack(spacing: 8) {
                        topStudioBar(snapshot: snap)

                        // Live "AI 正在调相机" Action Toast (2.6s high-contrast golden frosted pill)
                        if let toolToast = viewModel.visibleToolToast, !toolToast.isEmpty {
                            liveToolToastPill(toolToast)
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
                            .padding(.horizontal, 6)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        if viewModel.hasPausedSessionToResume && snap.phase == .paused {
                            resumePausedBanner
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        if viewModel.showMissingKeyAlert && !viewModel.hasActiveProviderCredentials {
                            missingAPIKeyBanner
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        Spacer(minLength: 0)

                        // Polaroid Mini-Thumbnail Pop-In Confirmation on Shot Capture
                        if let poppedShot = viewModel.recentCapturePopShot, snap.isRunning || snap.phase == .paused {
                            polaroidCapturePopCard(shot: poppedShot, totalCount: snap.capturedCount)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }

                        // Compact bottom-docked Listening / Ready pill (keeps center face framing 100% unobstructed!)
                        if viewModel.isListeningForBargeIn || snap.phase == .listening {
                            StudioVoiceListeningLeaf(
                                voiceDirector: viewModel.voiceDirector,
                                accent: opticalJade,
                                onTapToFinish: {
                                    viewModel.triggerBargeInVoice()
                                }
                            )
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        } else if snap.phase == .waitingForUser {
                            Button {
                                Task { await viewModel.sendQuickUtterance("好了，继续") }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "hand.thumbsup.circle.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(FuguangColor.brassGold)
                                    Text("好了，拍吧")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(FuguangColor.ivoryShutter)
                                }
                                .padding(.horizontal, 18)
                                .frame(minHeight: 44)
                                .fuguangGlassCapsule(accent: FuguangColor.brassGold, strokeWidth: FuguangMetric.hairline)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(FuguangTactileButtonStyle())
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }

                        bottomStudioConsole(snapshot: snap)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 8)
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
        .sheet(isPresented: $viewModel.isSummaryPresented, onDismiss: {
            if let req = pendingDarkroomRequest {
                pendingDarkroomRequest = nil
                onOpenDarkroomShot(req.shot, req.customRecipe, req.autoLaunchContactSheet)
            }
        }) {
            AgentShootSummarySheet(
                snapshot: viewModel.snapshot,
                onRenderQuickLook: { shot, recipe in
                    await viewModel.renderQuickLookJPEG(for: shot, recipe: recipe)
                },
                onSaveSelectedShots: { selectedShots in
                    await viewModel.saveSelectedShotsToPhotos(selectedShots)
                },
                onOpenInDarkroom: { shot, customRecipe, autoLaunchContactSheet in
                    pendingDarkroomRequest = (shot, customRecipe, autoLaunchContactSheet)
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

    // MARK: - Layer 0: Intentional Front Screen Softbox Ring (Zero Neon Debug Frame)

    @ViewBuilder
    private func screenSoftboxFillLayer(snapshot: AgentSessionSnapshot) -> some View {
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
        }
    }

    // MARK: - Center Stage (Countdown / Human-Stand Arrow Only — Center Face Area Unobstructed)

    @ViewBuilder
    private func centerStageLayer(snapshot: AgentSessionSnapshot) -> some View {
        if let count = snapshot.activeCountdown {
            Text("\(count)")
                .font(FuguangFont.countdownHero(size: 112))
                .foregroundStyle(FuguangColor.ivoryShutter)
                .shadow(color: .black.opacity(0.75), radius: 16, y: 4)
                .shadow(color: .black.opacity(0.55), radius: 4, y: 2)
                .allowsHitTesting(false)
                .transition(.scale(scale: 1.18).combined(with: .opacity))
        } else if snapshot.shouldShowHumanMoveArrow, let dir = snapshot.humanMoveDirection {
            humanMoveArrowOverlay(direction: dir, hint: snapshot.humanMoveHint)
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
            Image(systemName: symbol)
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(FuguangColor.brassGold)
                .fuguangGlassCircle(size: 72, accent: FuguangColor.brassGold, strokeWidth: FuguangMetric.activeStroke)
            Text((hint?.isEmpty == false ? hint : nil) ?? direction.defaultShortLabel)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(FuguangColor.ivoryShutter)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .fuguangGlassCapsule(accent: FuguangColor.brassGold, strokeWidth: FuguangMetric.hairline)
        }
    }
}
