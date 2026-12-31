@preconcurrency import AVFoundation
@preconcurrency import AVKit
import ImageIO
import FuguangCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

extension ViewfinderScreen {

    // MARK: - Viewfinder Canvas (Zero-Rebuild Metal Preview + Gravity-Rotated HUD)

    internal var viewfinderCanvas: some View {
        GeometryReader { geo in
            ZStack {
                MetalPreviewView(
                    cameraEngine: cameraEngine,
                    contentMode: .aspectFill,
                    isPaused: isPreviewPaused,
                    onTapToFocus: { normalizedImagePoint in
                        if viewModel.appCameraMode == .aiPhotographer {
                            agentViewModel.noteUserInteraction()
                            return
                        }
                        if !viewModel.pendingCandidates.isEmpty {
                            clearSubjectAlignmentState()
                            motionTracker.dismissGuidanceByUser()
                        }
                        if motionTracker.hasActiveGuidance || motionTracker.isAwaitingVerification {
                            cancelVerificationAndResetRound()
                            motionTracker.dismissGuidanceByUser()
                        }
                        let mappedRect = cameraEngine.previewRenderer.normalizedImageRectToViewRect(
                            CGRect(x: normalizedImagePoint.x, y: normalizedImagePoint.y, width: 0, height: 0),
                            in: geo.size
                        )
                        interactiveExposureBias = cameraEngine.telemetry.evBias
                        showFocusReticle(at: mappedRect.origin, locked: false)
                    },
                    onLongPressLockAEAF: { normalizedImagePoint in
                        if viewModel.appCameraMode == .aiPhotographer {
                            // MetalPreviewView.init(cameraEngine:) already invoked lockAEAF — immediately release
                            // so Studio mode never gets trapped with hidden AE/AF lock!
                            cameraEngine.unlockAEAF()
                            return
                        }
                        // MetalPreviewView.init(cameraEngine:) already invoked cameraEngine.lockAEAF(atNormalizedPoint:)
                        if settings.enableHaptics {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        }
                        let mappedRect = cameraEngine.previewRenderer.normalizedImageRectToViewRect(
                            CGRect(x: normalizedImagePoint.x, y: normalizedImagePoint.y, width: 0, height: 0),
                            in: geo.size
                        )
                        interactiveExposureBias = cameraEngine.telemetry.evBias
                        showFocusReticle(at: mappedRect.origin, locked: true)
                    },
                    onVerticalExposureDrag: { normalizedDeltaY in
                        if viewModel.appCameraMode == .aiPhotographer {
                            return
                        }
                        if !isAdjustingExposureDrag {
                            interactiveExposureBias = cameraEngine.telemetry.evBias
                            isAdjustingExposureDrag = true
                        }
                        let nextBias = min(max(interactiveExposureBias + Float(-normalizedDeltaY * 4.5), -2.5), 2.5)
                        interactiveExposureBias = nextBias
                        cameraEngine.setExposureBias(nextBias)
                        if focusReticlePoint == nil {
                            showFocusReticle(at: CGPoint(x: geo.size.width * 0.5, y: geo.size.height * 0.5), locked: cameraEngine.isAEAFUserLocked)
                        } else {
                            scheduleFocusReticleAutoHide(locked: cameraEngine.isAEAFUserLocked)
                        }
                    },
                    onPinchZoomScaleDelta: { _ in
                        if viewModel.activeHiddenFrame != nil {
                            viewModel.activeHiddenFrame = nil
                        }
                    }
                )

                // Live WYSIWYG Aspect Ratio Crop Mask (portrait-locked surface: 9:16 portrait == 16:9 landscape!)
                if cameraEngine.captureAspectRatio != .ratio4x3 {
                    AspectRatioFramingMask(aspectRatio: cameraEngine.captureAspectRatio)
                        .allowsHitTesting(false)
                }

                if settings.showGridOverlay {
                    RuleOfThirdsGridOverlay()
                        .allowsHitTesting(false)
                }

                // Focus Reticle + Vertical Sun EV Drag Indicator
                if let reticle = focusReticlePoint {
                    focusReticleWithExposureSun(at: reticle, in: geo.size)
                        .allowsHitTesting(false)
                        .transition(.scale(scale: 1.22).combined(with: .opacity))
                }

                // Shutter blink feedback
                Color.black
                    .opacity(shutterFlashOpacity)
                    .allowsHitTesting(false)

                // V5.2 In-Place AI Photographer Studio Overlay OR V3.0 Free-Shoot HUDs (ZERO session teardown, ZERO 262pt jump!)
                if viewModel.appCameraMode == .aiPhotographer {
                    AgentStudioView(
                        viewModel: agentViewModel,
                        orientationModel: orientationModel,
                        onOpenSettings: {
                            presentModalSheet(.settings)
                        },
                        onOpenDarkroomShot: { shot, customRecipe, autoLaunchContactSheet in
                            Task {
                                if let darkroomInput = await agentViewModel.makeDarkroomInput(
                                    for: shot,
                                    customRecipe: customRecipe,
                                    autoLaunchContactSheet: autoLaunchContactSheet
                                ) {
                                    presentFullScreenCover(.darkroom(darkroomInput))
                                } else {
                                    flashToast("照片载入失败，请稍后重试")
                                }
                            }
                        }
                    )
                } else {
                    // V2.4/V3.0 Gravity-Rotated HUD Overlay (inset cleanly inside floating topBar & bottomControlDeck)
                    if !cameraEngine.isCameraControlsFullscreen {
                        DirectorHUDOverlay(
                            motionTracker: motionTracker,
                            orientationModel: orientationModel,
                            telemetry: cameraEngine.telemetry,
                            activeHardwarePlan: cameraEngine.lastSolvedPlan,
                            recentlyAIAdjustedFields: cameraEngine.recentlyAIAdjustedFields,
                            isHardwareLockedByAI: cameraEngine.isHardwareLockedByAI,
                            isAnalyzing: viewModel.isAnalyzingDirector,
                            isSlowNetworkAnalyzing: viewModel.isSlowNetworkAnalyzing,
                            isAEAFUserLocked: cameraEngine.isAEAFUserLocked,
                            countdownRemaining: viewModel.countdownRemaining,
                            thermalWarning: thermalBannerText,
                            isProMode: settings.isProMode,
                            hideCenterGuidance: viewModel.showVoiceCommandOverlay,
                            activeSubjectLabel: activeSubjectLabel,
                            hasLockedSubjectSelection: viewModel.lockedSubject != nil,
                            pendingCandidates: viewModel.pendingCandidates,
                            isSubjectSelectionMode: viewModel.isSubjectSelectionMode,
                            isCinemaLookActive: viewModel.activeCinemaLook != nil && isUserOnNeutralOrCinemaLook,
                            cinemaLookCaption: viewModel.activeCinemaLook.map { cleanCinemaPillTitle(for: $0) },
                            cinemaWhisperText: viewModel.cinemaWhisperText,
                            activeOpticalIntent: viewModel.activeOpticalIntent,
                            onDismissGuidance: {
                                cancelVerificationAndResetRound()
                                cancelInFlightDirectorAnalysis()
                                motionTracker.dismissGuidanceByUser()
                            },
                            onCancelAnalyzing: {
                                cancelInFlightDirectorAnalysis()
                                if viewModel.lockedSubject != nil && activeSubjectLabel == nil {
                                    clearSubjectAlignmentState()
                                }
                            },
                            onUnlockAEAF: {
                                cameraEngine.unlockAEAF()
                                focusReticlePoint = nil
                                isAdjustingExposureDrag = false
                            },
                            onCancelCountdown: {
                                cancelCountdown()
                            },
                            onClearLockedSubject: {
                                clearSubjectAlignmentState()
                                cancelVerificationAndResetRound()
                                cancelInFlightDirectorAnalysis(resetSession: true)
                                motionTracker.dismissGuidanceByUser()
                            },
                            onDismissCandidates: {
                                clearSubjectAlignmentState()
                                cancelVerificationAndResetRound()
                                cancelInFlightDirectorAnalysis()
                                motionTracker.dismissGuidanceByUser()
                            },
                            onSelectCandidate: { candidate in
                                handleCandidateSelected(candidate)
                            },
                            onEnterLassoMode: {
                                enterSubjectSelectionMode()
                            },
                            onResetCinemaLook: {
                                resetLiveCinemaLookIfActive(markDismissedForScene: true)
                            },
                            onTapTelemetryBar: {
                                if settings.isProMode {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        showProApertureStrip.toggle()
                                    }
                                }
                            }
                        )
                        .padding(.top, 52)
                        .padding(.bottom, 212)
                    }

                    // V2.4/V3.0 Interactive Candidate Pins, Confirmation Brackets, Leica Hidden Frame & Freehand Lasso Canvas
                    if !cameraEngine.isCameraControlsFullscreen {
                        SubjectSelectionOverlay(
                            previewRenderer: cameraEngine.previewRenderer,
                            orientationModel: orientationModel,
                            isSelectionMode: viewModel.isSubjectSelectionMode && viewModel.countdownRemaining == nil,
                            candidates: (viewModel.isAnalyzingDirector || viewModel.countdownRemaining != nil) ? [] : viewModel.pendingCandidates,
                            confirmedSubjectBox: viewModel.detectedSubjectBox,
                            confirmedSubjectName: activeSubjectLabel,
                            confirmedFlashToken: viewModel.confirmedSubjectFlashToken,
                            hiddenFrame: (viewModel.isAnalyzingDirector || viewModel.countdownRemaining != nil || viewModel.isSubjectSelectionMode || !viewModel.pendingCandidates.isEmpty) ? nil : viewModel.activeHiddenFrame,
                            onSelectCandidate: { candidate in
                                handleCandidateSelected(candidate)
                            },
                            onCompleteUserSelection: { selection in
                                handleUserSelectionCompleted(selection)
                            },
                            onCancelSelectionMode: {
                                withAnimation(.snappy(duration: 0.18)) {
                                    viewModel.isSubjectSelectionMode = false
                                }
                            },
                            onAcceptHiddenFrame: { frame in
                                acceptHiddenFrame(frame)
                            },
                            onDismissHiddenFrame: {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    viewModel.activeHiddenFrame = nil
                                }
                            }
                        )
                        .padding(.top, 52)
                        .padding(.bottom, 212)
                    }

                    // Isolated 0Hz DockKit Auto-Connect Banner (appears only when Flow 2 Pro docks in Free Shoot!)
                    if !cameraEngine.isCameraControlsFullscreen && !viewModel.dismissedDockKitPrompt {
                        DockKitConnectedBannerLeaf(
                            dockKit: dockKitController,
                            onEnterAIStudio: {
                                withAnimation(.snappy(duration: 0.22)) {
                                    viewModel.appCameraMode = .aiPhotographer
                                }
                            },
                            onDismiss: {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    viewModel.dismissedDockKitPrompt = true
                                }
                            }
                        )
                        .padding(.top, 52)
                    }
                }

                // Gravity-rotated overlays (banners, voice bar, toasts, burst & permission cards stay upright in landscape!)
                let isRotatedLandscape = orientationModel.physicalOrientation != .portrait
                let overlayW = isRotatedLandscape ? geo.size.height : geo.size.width
                let overlayH = isRotatedLandscape ? geo.size.width : geo.size.height

                ZStack {
                    // Actionable No-API-Key banner with 44×44 dismiss button + auto-dismiss
                    if viewModel.showMissingKeyBanner && !settings.hasConfiguredAIKey {
                        VStack {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color("AccentColor"))
                                Text("配置 AI 密钥后开启拍照引导")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                Spacer(minLength: 2)
                                Button("去设置") {
                                    dismissMissingKeyBanner()
                                    presentModalSheet(.settings)
                                }
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Color("AccentColor"), in: Capsule())

                                Button {
                                    dismissMissingKeyBanner()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.78))
                                        .frame(width: 36, height: 36)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("关闭提示")
                            }
                            .padding(.leading, 14)
                            .padding(.trailing, 4)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.84), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.55), lineWidth: 0.8))
                            .padding(.horizontal, 12)
                            .padding(.top, cameraEngine.isAEAFUserLocked ? 52 : 10)
                            Spacer()
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    // Live Hold-to-Talk Voice Command Overlay
                    if viewModel.showVoiceCommandOverlay {
                        VStack {
                            Spacer()
                            VoiceCommandBar(
                                recognizer: speechRecognizer,
                                isPushToTalk: true,
                                onCancel: {
                                    viewModel.showVoiceCommandOverlay = false
                                },
                                onSubmit: { spoken in
                                    viewModel.showVoiceCommandOverlay = false
                                    Task { await triggerDirectorAnalysis(userIntent: spoken) }
                                }
                            )
                            .frame(maxWidth: 420)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 48)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    // Transient toast (hidden when camera permission is denied)
                    if cameraEngine.authorizationStatus == .authorized,
                       let toast = viewModel.directorErrorToast ?? cameraEngine.lastErrorMessage {
                        VStack {
                            Text(toast)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(.black.opacity(0.80), in: Capsule())
                                .overlay(Capsule().strokeBorder(.orange.opacity(0.55), lineWidth: 0.8))
                                .padding(.top, (viewModel.showMissingKeyBanner || cameraEngine.isAEAFUserLocked || viewModel.isAnalyzingDirector || activeSubjectLabel != nil || viewModel.lockedSubject != nil) ? 62 : 14)
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }

                    // Burst capture badge
                    if cameraEngine.isCapturingBurst {
                        VStack {
                            HStack(spacing: 6) {
                                Circle().fill(.red).frame(width: 8, height: 8)
                                Text("连拍中 \(cameraEngine.burstBuffer.count)/5")
                                    .font(.caption.monospacedDigit().weight(.bold))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.78), in: Capsule())
                            .padding(.top, 14)
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }

                    if cameraEngine.authorizationStatus == .denied || cameraEngine.authorizationStatus == .restricted {
                        cameraPermissionOverlay
                    } else if cameraEngine.isSessionInterrupted {
                        sessionInterruptionOverlay
                    }
                }
                .frame(width: overlayW, height: overlayH)
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
            }
        }
    }

    internal func focusReticleWithExposureSun(at point: CGPoint, in size: CGSize) -> some View {
        let clampedX = min(max(point.x, 42), max(42, size.width - 42))
        let clampedY = min(max(point.y, 42), max(42, size.height - 42))
        let sunOnLeft = clampedX > size.width - 78
        let displayEV = isAdjustingExposureDrag ? interactiveExposureBias : cameraEngine.telemetry.evBias
        let normalizedEV = CGFloat(min(max(displayEV / 2.5, -1.0), 1.0))

        return HStack(spacing: 8) {
            if sunOnLeft {
                exposureSunBar(normalizedEV: normalizedEV)
            }
            ZStack {
                LeicaFocusBracketsShape(cornerLength: 13)
                    .stroke(Color.black.opacity(0.55), style: StrokeStyle(lineWidth: 2.2, lineCap: .square))
                    .frame(width: 64, height: 64)
                LeicaFocusBracketsShape(cornerLength: 13)
                    .stroke(FuguangColor.brassGold, style: StrokeStyle(lineWidth: FuguangMetric.activeStroke, lineCap: .square))
                    .frame(width: 64, height: 64)
            }
            if !sunOnLeft {
                exposureSunBar(normalizedEV: normalizedEV)
            }
        }
        .position(x: clampedX + (sunOnLeft ? -14 : 14), y: clampedY)
    }

    internal func exposureSunBar(normalizedEV: CGFloat) -> some View {
        ZStack {
            if isAdjustingExposureDrag || abs(cameraEngine.telemetry.evBias) > 0.08 {
                Capsule()
                    .fill(Color.black.opacity(0.45))
                    .frame(width: 2.0, height: 62)
                Capsule()
                    .fill(FuguangColor.brassGold.opacity(0.88))
                    .frame(width: 1.0, height: 62)
            }
            Image(systemName: "sun.max.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FuguangColor.brassGold)
                .shadow(color: .black.opacity(0.75), radius: 2.5)
                .offset(y: -normalizedEV * 25.0)
        }
        .frame(width: 20, height: 66)
    }

    internal var thermalBannerText: String? {
        switch cameraEngine.thermalDegradationLevel {
        case .none:
            return nil
        case .moderate:
            return "手机有点烫，已暂停自动引导"
        case .severe:
            return "机身过热保护，已优先保证稳定拍摄"
        }
    }

    internal var cameraPermissionOverlay: some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.fill")
                .font(.largeTitle)
                .foregroundStyle(Color("AccentColor"))
            Text("需要相机权限")
                .font(.headline)
            Text("请在系统「设置 → 扶光」中打开相机开关，即可开始拍照。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                Link("去开启权限", destination: settingsURL)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color("AccentColor"), in: Capsule())
            }
        }
        .padding(24)
        .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 20))
    }

    internal var sessionInterruptionOverlay: some View {
        VStack(spacing: 8) {
            Image(systemName: "pause.circle.fill")
                .font(.title)
                .foregroundStyle(.orange)
            Text(cameraEngine.interruptionMessage ?? "相机画面暂时中断，恢复后自动继续")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
        }
        .padding(18)
        .background(.black.opacity(0.80), in: RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: - Live WYSIWYG Aspect Ratio Framing Mask (Swaps 16:9 / 9:16 via Physical Gravity Orientation!)

internal struct AspectRatioFramingMask: View {
    let aspectRatio: CaptureAspectRatio

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            // On a Portrait-locked viewfinder surface (`w < h`), a `9:16` width:height crop box is
            // identically a `9:16` vertical widescreen frame in Portrait AND a `16:9` cinema letterbox
            // frame when the phone is rotated 90° sideways into Landscape!
            let targetRatio: CGFloat = {
                switch aspectRatio {
                case .ratio4x3: return w / max(h, 1)
                case .ratio1x1: return 1.0
                case .ratio16x9: return 9.0 / 16.0
                }
            }()

            let currentRatio = w / max(h, 1)
            let cropWidth: CGFloat = currentRatio > targetRatio ? h * targetRatio : w
            let cropHeight: CGFloat = currentRatio > targetRatio ? h : w / targetRatio
            let barW = max(0, (w - cropWidth) * 0.5)
            let barH = max(0, (h - cropHeight) * 0.5)

            ZStack {
                if barH > 1 {
                    VStack(spacing: 0) {
                        Color.black.opacity(0.66).frame(height: barH)
                        Spacer(minLength: 0)
                        Color.black.opacity(0.66).frame(height: barH)
                    }
                }
                if barW > 1 {
                    HStack(spacing: 0) {
                        Color.black.opacity(0.66).frame(width: barW)
                        Spacer(minLength: 0)
                        Color.black.opacity(0.66).frame(width: barW)
                    }
                }
                Rectangle()
                    .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.7)
                    .frame(width: cropWidth, height: cropHeight)
            }
        }
    }
}
// MARK: - Rule-of-Thirds Composition Grid (Outdoor Contrast Shadow)

internal struct RuleOfThirdsGridOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Path { path in
                for i in 1...2 {
                    let x = w * CGFloat(i) / 3.0
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: h))

                    let y = h * CGFloat(i) / 3.0
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: w, y: y))
                }
            }
            .stroke(Color.white.opacity(0.28), lineWidth: 0.65)
            .shadow(color: .black.opacity(0.65), radius: 1.5)
        }
    }
}

private struct LeicaFocusBracketsShape: Shape {
    let cornerLength: CGFloat

    func path(in rect: CGRect) -> Path {
        let len = min(cornerLength, min(rect.width, rect.height) * 0.4)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + len))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + len, y: rect.minY))

        p.move(to: CGPoint(x: rect.maxX - len, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + len))

        p.move(to: CGPoint(x: rect.maxX, y: rect.maxY - len))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - len, y: rect.maxY))

        p.move(to: CGPoint(x: rect.minX + len, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - len))
        return p
    }
}
