import FuguangCore
import SwiftUI
@preconcurrency import UIKit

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

    internal let emerald = Color(red: 0.28, green: 0.90, blue: 0.56)
    internal let cyan = Color(red: 0.30, green: 0.84, blue: 0.96)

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

                // 0.5 Crisp Shutter Flash Feedback on Agent Capture
                if viewModel.shutterFlashOpacity > 0.001 {
                    Color.white
                        .opacity(viewModel.shutterFlashOpacity)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }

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

                        if viewModel.showMissingKeyAlert && !viewModel.hasActiveProviderCredentials {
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
        } else if viewModel.isListeningForBargeIn || (!viewModel.isUsingQwenRealtime && snapshot.phase == .listening) {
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

}
