@preconcurrency import AVFoundation
@preconcurrency import AVKit
import ImageIO
import FuguangCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

extension ViewfinderScreen {

    // MARK: - Top Bar (True ZStack-Centered, Icons Rotate Smoothly via CoreMotion Gravity!)

    internal var topBar: some View {
        let isAutoOn = settings.isAutoGuidanceEnabled
        return ZStack {
            // Center: Aspect Ratio (+ RAW & Variable Aperture toggles in Pro Mode — unified 36pt obsidian glass!)
            HStack(spacing: 6) {
                aspectRatioPillButton
                if settings.isProMode {
                    Button {
                        cycleCaptureFormat()
                    } label: {
                        Text(cameraEngine.effectiveCaptureFormat.displayName)
                            .font(FuguangFont.opticalReadout(size: 10.5, weight: .semibold))
                            .tracking(0.4)
                            .foregroundStyle(cameraEngine.effectiveCaptureFormat == .heif ? FuguangColor.ivoryShutter.opacity(0.84) : FuguangColor.brassGold)
                            .padding(.horizontal, 10)
                            .frame(minHeight: FuguangMetric.controlBarHeight)
                            .fuguangGlassCapsule(accent: cameraEngine.effectiveCaptureFormat == .heif ? nil : FuguangColor.brassGold)
                            .rotationEffect(iconRotationAngle)
                            .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(FuguangTactileButtonStyle())
                    .accessibilityLabel("切换 RAW 与 HEIF 格式")

                    if cameraEngine.capabilities.supportsVariableAperture {
                        Button {
                            withAnimation(FuguangMotion.opticalSnap) {
                                showProApertureStrip.toggle()
                            }
                        } label: {
                            Text(VariableApertureBridge.formatApertureStop(cameraEngine.telemetry.aperture))
                                .font(FuguangFont.opticalReadout(size: 10.5, weight: .semibold))
                                .foregroundStyle(showProApertureStrip ? FuguangColor.brassGold : FuguangColor.ivoryShutter.opacity(0.90))
                                .padding(.horizontal, 10)
                                .frame(minHeight: FuguangMetric.controlBarHeight)
                                .fuguangGlassCapsule(
                                    accent: showProApertureStrip ? FuguangColor.brassGold : nil,
                                    strokeWidth: showProApertureStrip ? FuguangMetric.activeStroke : FuguangMetric.hairline
                                )
                                .rotationEffect(iconRotationAngle)
                                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(FuguangTactileButtonStyle())
                        .accessibilityLabel("手动光圈档位")
                    }
                }
            }

            HStack(spacing: 0) {
                // Left: Unified 36pt Obsidian-Glass Auto Guidance pill + Flash
                HStack(spacing: 2) {
                    Button {
                        toggleAutoGuidance()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(isAutoOn ? FuguangColor.brassGold : FuguangColor.ivoryShutter.opacity(0.68))
                            Text("自动")
                                .font(FuguangFont.microLabel)
                                .lineLimit(1)
                        }
                        .foregroundStyle(isAutoOn ? FuguangColor.brassGold : FuguangColor.ivoryShutter.opacity(0.76))
                        .padding(.horizontal, 11)
                        .frame(minHeight: FuguangMetric.controlBarHeight)
                        .fuguangGlassCapsule(
                            accent: isAutoOn ? FuguangColor.brassGold : nil,
                            strokeWidth: isAutoOn ? FuguangMetric.activeStroke : FuguangMetric.hairline
                        )
                        .rotationEffect(iconRotationAngle)
                        .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(FuguangTactileButtonStyle())
                    .accessibilityLabel(isAutoOn ? "关闭自动拍照引导" : "开启自动拍照引导")

                    flashToggleButton
                }

                Spacer(minLength: 0)

                // Right: Self-Timer + Settings gear (with SideStore update dot)
                HStack(spacing: 0) {
                    timerToggleButton
                    settingsGearButton
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
    }

    internal var flashToggleButton: some View {
        let isAvailable = cameraEngine.isFlashSupported || cameraEngine.cameraPosition == .front
        let iconName: String = {
            switch cameraEngine.flashMode {
            case .auto: return "bolt.badge.automatic.fill"
            case .on: return "bolt.fill"
            case .off: return "bolt.slash.fill"
            }
        }()
        let tintColor: Color = {
            switch cameraEngine.flashMode {
            case .on: return Color("AccentColor")
            case .auto: return .white.opacity(0.90)
            case .off: return .white.opacity(0.48)
            }
        }()

        return Button {
            cameraEngine.cycleFlashMode()
            flashToast("闪光灯：\(cameraEngine.flashMode.displayName)")
        } label: {
            Image(systemName: iconName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isAvailable ? tintColor : .white.opacity(0.28))
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isAvailable)
        .accessibilityLabel("闪光灯：\(cameraEngine.flashMode.displayName)")
    }

    internal var timerToggleButton: some View {
        Button {
            viewModel.selfTimer = viewModel.selfTimer.next
            if let badge = viewModel.selfTimer.badgeLabel {
                flashToast("定时拍摄：\(badge)")
            } else {
                cancelCountdown()
                flashToast("定时拍摄：关闭")
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "timer")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(viewModel.selfTimer == .off ? .white.opacity(0.80) : Color("AccentColor"))
                if let badge = viewModel.selfTimer.badgeLabel {
                    Text(badge)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color("AccentColor"), in: Capsule())
                        .offset(x: 9, y: -7)
                }
            }
            .rotationEffect(iconRotationAngle)
            .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(viewModel.selfTimer == .off ? "定时拍摄：关闭" : "定时拍摄：\(viewModel.selfTimer.rawValue)秒")
    }

    internal var aspectRatioPillButton: some View {
        let isCustom = cameraEngine.captureAspectRatio != .ratio4x3
        return Button {
            viewModel.activeHiddenFrame = nil
            cameraEngine.cycleCaptureAspectRatio()
        } label: {
            Text(cameraEngine.captureAspectRatio.rawValue)
                .font(FuguangFont.opticalReadout(size: 11, weight: .semibold))
                .tracking(0.4)
                .foregroundStyle(isCustom ? FuguangColor.brassGold : FuguangColor.ivoryShutter.opacity(0.88))
                .padding(.horizontal, 11)
                .frame(minHeight: FuguangMetric.controlBarHeight)
                .fuguangGlassCapsule(
                    accent: isCustom ? FuguangColor.brassGold : nil,
                    strokeWidth: isCustom ? FuguangMetric.activeStroke : FuguangMetric.hairline
                )
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(FuguangTactileButtonStyle())
        .accessibilityLabel("切换画面比例：当前 \(cameraEngine.captureAspectRatio.rawValue)")
    }

    internal var settingsGearButton: some View {
        Button {
            presentModalSheet(.settings)
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white.opacity(0.90))
                if updateChecker.availableUpdate != nil {
                    Circle()
                        .fill(Color("AccentColor"))
                        .frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(.black, lineWidth: 1.2))
                        .offset(x: 4, y: -3)
                }
            }
            .rotationEffect(iconRotationAngle)
            .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(updateChecker.availableUpdate != nil ? "设置（有新版本可用）" : "设置")
    }

    internal var flipCameraButton: some View {
        Button {
            viewModel.captureSequence &+= 1
            cancelCountdown()
            viewModel.activeHiddenFrame = nil
            clearSubjectAlignmentState()
            resetLiveCinemaLookIfActive(markDismissedForScene: false)
            cancelVerificationAndResetRound()
            cancelInFlightDirectorAnalysis(resetSession: true)
            motionTracker.clearGuidance()
            cameraEngine.toggleCameraPosition()
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(FuguangColor.ivoryShutter.opacity(0.92))
                .fuguangGlassCircle(size: 38)
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(FuguangTactileButtonStyle())
        .accessibilityLabel("切换前后镜头")
    }

    internal func toggleAutoGuidance() {
        let nextState = !settings.isAutoGuidanceEnabled
        if nextState && !settings.hasConfiguredAIKey {
            presentMissingKeyBanner()
            return
        }
        settings.isAutoGuidanceEnabled = nextState
        if !nextState {
            viewModel.activeHiddenFrame = nil
            resetLiveCinemaLookIfActive(markDismissedForScene: false)
            clearSubjectAlignmentState()
            cancelVerificationAndResetRound()
            cancelInFlightDirectorAnalysis(resetSession: true)
            motionTracker.clearGuidance()
        }
    }
    internal var cameraModeSwitchStrip: some View {
        HStack(spacing: 32) {
            ForEach(FuguangMode.allCases, id: \.self) { mode in
                let isSelected = (viewModel.appCameraMode == mode)
                Button {
                    guard viewModel.appCameraMode != mode else { return }
                    FuguangHapticsEngine.shared.playFilmRollDetent()
                    withAnimation(FuguangMotion.opticalSnap) {
                        viewModel.appCameraMode = mode
                    }
                } label: {
                    VStack(spacing: 5) {
                        Text(mode.rawValue)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .tracking(0.8)
                            .foregroundStyle(isSelected ? FuguangColor.brassGold : Color.white.opacity(0.45))

                        Circle()
                            .fill(isSelected ? FuguangColor.brassGold : Color.clear)
                            .frame(width: 4, height: 4)
                    }
                    .frame(minWidth: 78, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FuguangTactileButtonStyle())
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 44)
        .padding(.vertical, 2)
        .background(Color.black)
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    let target: FuguangMode = value.translation.width < 0 ? .freeShoot : .aiPhotographer
                    guard viewModel.appCameraMode != target else { return }
                    FuguangHapticsEngine.shared.playFilmRollDetent()
                    withAnimation(FuguangMotion.opticalSnap) {
                        viewModel.appCameraMode = target
                    }
                }
        )
    }

    internal func handleCameraModeChanged(_ newMode: FuguangMode) {
        if newMode == .aiPhotographer {
            cancelCountdown()
            viewModel.activeHiddenFrame = nil
            clearSubjectAlignmentState()
            cancelVerificationAndResetRound()
            cancelInFlightDirectorAnalysis()
            motionTracker.clearGuidance()
            if cameraEngine.isAEAFUserLocked {
                cameraEngine.unlockAEAF()
            }
            focusReticlePoint = nil
            isAdjustingExposureDrag = false
            Task { await agentViewModel.enterStudioMode() }
        } else {
            viewModel.autoSteadyOfflineBackoffUntil = nil
            viewModel.isLiveCinemaLookDismissedForScene = false
            motionTracker.clearGuidance()
            motionTracker.setAutoSteadyPaused(isSubjectInteractionActive)
            FuguangLog.info(
                "Switched mode to 自由拍 (autoGuidance=\(settings.isAutoGuidanceEnabled), hasKey=\(settings.hasConfiguredAIKey))",
                category: .ui
            )
            Task {
                await agentViewModel.exitStudioMode()
                if cameraEngine.isHardwareLockedByAI {
                    await cameraEngine.resetToAutomatic()
                }
            }
        }
    }

    internal var zoomWheel: some View {
        let stops = cameraEngine.capabilities.availableZoomFactors
        let currentZoom = cameraEngine.telemetry.zoomFactor

        return HStack(spacing: 2) {
            ForEach(stops, id: \.self) { factor in
                let isSelected = isZoomFactorActive(factor, current: currentZoom, allStops: stops)
                Button {
                    viewModel.activeHiddenFrame = nil
                    cameraEngine.setDisplayZoomFactor(factor, animated: true)
                } label: {
                    Text(formatZoomStop(factor, currentZoom: currentZoom, isSelected: isSelected))
                        .font(FuguangFont.opticalReadout(size: isSelected ? 11.5 : 10.5, weight: isSelected ? .bold : .medium))
                        .foregroundStyle(isSelected ? FuguangColor.brassGold : FuguangColor.ivoryShutter.opacity(0.80))
                        .frame(width: 30, height: 30)
                        .background(
                            Circle()
                                .fill(isSelected ? Color.white.opacity(0.14) : Color.clear)
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(isSelected ? FuguangColor.brassGold.opacity(0.85) : Color.clear, lineWidth: FuguangMetric.activeStroke)
                        )
                        .rotationEffect(iconRotationAngle)
                        .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                        .frame(minWidth: 36, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(FuguangTactileButtonStyle())
            }
        }
        .padding(.horizontal, 6)
        .frame(height: FuguangMetric.controlBarHeight)
        .fuguangGlassCapsule()
    }
    internal var proApertureStripContent: some View {
        HStack(spacing: 6) {
            if cameraEngine.capabilities.supportsVariableAperture {
                ForEach(cameraEngine.capabilities.supportedApertureStops, id: \.self) { stop in
                    let isSelected = abs(cameraEngine.telemetry.aperture - stop) < 0.12
                    Button {
                        cameraEngine.setPhysicalAperture(stop)
                    } label: {
                        Text(VariableApertureBridge.formatApertureStop(stop))
                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(isSelected ? .black : .white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? Color("AccentColor") : Color.white.opacity(0.10),
                                in: Capsule()
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if cameraEngine.isHardwareLockedByAI {
                Button("恢复自动") {
                    Task { await cameraEngine.resetToAutomatic() }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.16), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
        }
    }
    // MARK: - Zoom Formatting Helpers (Live Pinch Readout e.g. `1.7x`)

    internal func isZoomFactorActive(_ factor: Double, current: Double, allStops: [Double]) -> Bool {
        guard let closest = allStops.min(by: { abs($0 - current) < abs($1 - current) }) else {
            return false
        }
        return abs(closest - factor) < 0.01
    }

    internal func formatZoomStop(_ factor: Double, currentZoom: Double, isSelected: Bool) -> String {
        if isSelected {
            let value = abs(currentZoom - factor) > 0.08 ? currentZoom : factor
            if abs(value.rounded() - value) < 0.05 {
                return "\(Int(value.rounded()))x"
            }
            return String(format: "%.1fx", value)
        }
        if abs(factor.rounded() - factor) < 0.05 {
            return "\(Int(factor.rounded()))"
        }
        return String(format: "%.1f", factor)
    }
}

// MARK: - Isolated 0Hz DockKit Auto-Connect Prompt Leaf

@MainActor
internal struct DockKitConnectedBannerLeaf: View {
    @ObservedObject var dockKit: DockKitGimbalController
    let onEnterAIStudio: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        if dockKit.isConnected {
            VStack {
                HStack(spacing: 8) {
                    Image(systemName: "link.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(FuguangColor.opticalJade)
                    Button(action: onEnterAIStudio) {
                        Text("已连接 \(dockKit.accessoryName.isEmpty ? "Flow 2 Pro" : dockKit.accessoryName) · 开启 AI 摄影师 →")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(FuguangColor.ivoryShutter)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .buttonStyle(FuguangTactileButtonStyle())

                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(FuguangTactileButtonStyle())
                    .accessibilityLabel("关闭云台提示")
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .padding(.vertical, 5)
                .fuguangGlassCapsule(accent: FuguangColor.opticalJade, strokeWidth: FuguangMetric.hairline)
                .padding(.top, 10)
                Spacer()
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
