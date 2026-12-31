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

    internal let emerald = Color(red: 0.28, green: 0.90, blue: 0.56)
    internal let cyan = Color(red: 0.30, green: 0.84, blue: 0.96)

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

    // MARK: - Center Stage (Countdown / Human-Stand Arrow / Ready Prompt)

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
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(cyan)
                    Text("准备好说「好了」或点这里")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7)
                )
                .shadow(color: .black.opacity(0.55), radius: 12, y: 4)
            }
            .buttonStyle(.plain)
        } else if viewModel.isListeningForBargeIn || (!viewModel.isUsingQwenRealtime && snapshot.phase == .listening) {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(Color.black.opacity(0.78))
                        .frame(width: 72, height: 72)
                    Circle()
                        .strokeBorder(emerald, lineWidth: 2.2)
                        .frame(width: 68, height: 68)
                    Image(systemName: "waveform")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(emerald)
                }
                Text("正在听你说…")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.82), in: Capsule())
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
                    .fill(Color.black.opacity(0.82))
                    .frame(width: 78, height: 78)
                    .overlay(Circle().strokeBorder(Color("AccentColor"), lineWidth: 2.2))
                Image(systemName: symbol)
                    .font(.system(size: 36, weight: .heavy))
                    .foregroundStyle(Color("AccentColor"))
            }
            Text((hint?.isEmpty == false ? hint : nil) ?? direction.defaultShortLabel)
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.84), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7))
        }
        .shadow(color: .black.opacity(0.60), radius: 10, y: 4)
    }
}
