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
            // Center: Aspect Ratio (+ RAW & Variable Aperture toggles in Pro Mode — cleanly fits 393pt with zero Zoom Row overlap!)
            HStack(spacing: 4) {
                aspectRatioPillButton
                if settings.isProMode {
                    Button {
                        cycleCaptureFormat()
                    } label: {
                        Text(cameraEngine.effectiveCaptureFormat.displayName)
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(cameraEngine.effectiveCaptureFormat == .heif ? .white.opacity(0.75) : Color("AccentColor"))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.09), in: Capsule())
                            .rotationEffect(iconRotationAngle)
                            .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换 RAW 与 HEIF 格式")

                    if cameraEngine.capabilities.supportsVariableAperture {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                showProApertureStrip.toggle()
                            }
                        } label: {
                            Text(VariableApertureBridge.formatApertureStop(cameraEngine.telemetry.aperture))
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(showProApertureStrip ? .black : Color("AccentColor"))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 5)
                                .background(
                                    showProApertureStrip ? Color("AccentColor") : Color.white.opacity(0.09),
                                    in: Capsule()
                                )
                                .rotationEffect(iconRotationAngle)
                                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("手动光圈档位")
                    }
                }
            }

            HStack(spacing: 0) {
                // Left: Compact Auto Guidance toggle (rotates cleanly ±90°!) + Flash
                HStack(spacing: 2) {
                    Button {
                        toggleAutoGuidance()
                    } label: {
                        VStack(spacing: 1) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(isAutoOn ? Color("AccentColor") : .white.opacity(0.68))
                            Text("自动")
                                .font(.system(size: 9.5, weight: .bold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isAutoOn ? .white : .white.opacity(0.72))
                        .frame(width: 44, height: 36)
                        .background(
                            isAutoOn ? Color("AccentColor").opacity(0.28) : Color.white.opacity(0.11),
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(
                                isAutoOn ? Color("AccentColor") : Color.white.opacity(0.12),
                                lineWidth: 0.9
                            )
                        )
                        .rotationEffect(iconRotationAngle)
                        .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                        .frame(width: 48, height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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
        Button {
            viewModel.activeHiddenFrame = nil
            cameraEngine.cycleCaptureAspectRatio()
        } label: {
            Text(cameraEngine.captureAspectRatio.rawValue)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(cameraEngine.captureAspectRatio == .ratio4x3 ? .white.opacity(0.84) : Color("AccentColor"))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.09), in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        cameraEngine.captureAspectRatio == .ratio4x3 ? Color.white.opacity(0.14) : Color("AccentColor").opacity(0.65),
                        lineWidth: 0.75
                    )
                )
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 40, height: 40)
                .background(Color.white.opacity(0.12), in: Circle())
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
        HStack(spacing: 12) {
            ForEach(FuguangMode.allCases, id: \.self) { mode in
                let isSelected = (viewModel.appCameraMode == mode)
                Button {
                    guard viewModel.appCameraMode != mode else { return }
                    FuguangHapticsEngine.shared.playFilmRollDetent()
                    withAnimation(.snappy(duration: 0.22)) {
                        viewModel.appCameraMode = mode
                    }
                } label: {
                    HStack(spacing: 5) {
                        if mode == .aiPhotographer {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11, weight: .bold))
                        }
                        Text(mode.rawValue)
                            .font(.system(size: 13.5, weight: isSelected ? .heavy : .semibold))
                    }
                    .foregroundStyle(isSelected ? .black : .white.opacity(0.76))
                    .padding(.horizontal, 16)
                    .frame(minWidth: 96, minHeight: 34)
                    .background(
                        isSelected ? Color("AccentColor") : Color.white.opacity(0.08),
                        in: Capsule()
                    )
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
                    withAnimation(.snappy(duration: 0.22)) {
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
            Task { await agentViewModel.exitStudioMode() }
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
                        .font(.system(size: isSelected ? 11.5 : 10.5, weight: isSelected ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(isSelected ? Color("AccentColor") : .white.opacity(0.84))
                        .frame(minWidth: 32, minHeight: 30)
                        .background(
                            Circle()
                                .fill(isSelected ? Color.white.opacity(0.18) : Color.white.opacity(0.07))
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(isSelected ? Color("AccentColor").opacity(0.85) : Color.clear, lineWidth: 1.0)
                        )
                        .rotationEffect(iconRotationAngle)
                        .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                        .frame(minWidth: 38, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 6)
        .background(Color.white.opacity(0.06), in: Capsule())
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
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color(red: 0.28, green: 0.90, blue: 0.56))
                    Button(action: onEnterAIStudio) {
                        Text("已连接 \(dockKit.accessoryName.isEmpty ? "Flow 2 Pro" : dockKit.accessoryName) · 开启 AI 摄影师 →")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .buttonStyle(.plain)

                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭云台提示")
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .padding(.vertical, 5)
                .background(.black.opacity(0.84), in: Capsule())
                .overlay(
                    Capsule().strokeBorder(Color(red: 0.28, green: 0.90, blue: 0.56).opacity(0.70), lineWidth: 0.9)
                )
                .padding(.top, 10)
                Spacer()
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
