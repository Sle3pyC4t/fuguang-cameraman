import FuguangCore
import SwiftUI
@preconcurrency import UIKit

extension AgentStudioView {

    // MARK: - Top Studio Bar (Clean Apple-Craft, >=44×44 HIG Targets, High-Contrast Scrim over Bright Ceilings)

    internal func topStudioBar(snapshot: AgentSessionSnapshot) -> some View {
        let isActiveOrPaused = snapshot.isRunning || snapshot.phase == .paused
        return HStack(spacing: 6) {
            // 1. Emerald Gimbal Pill ONLY when Flow 2 Pro is physically connected (ZERO undocked NFC nag!)
            if snapshot.actuatorMode.isGimbalConnected {
                HStack(spacing: 4) {
                    Image(systemName: "link")
                        .font(.system(size: 11, weight: .bold))
                    Text(snapshot.actuatorMode.shortAccessoryName ?? "Flow 2 Pro")
                        .font(.system(size: 11.5, weight: .bold))
                        .lineLimit(1)
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 11)
                .frame(minHeight: 36)
                .background(emerald, in: Capsule())
                .frame(minHeight: 44)
            }

            // 2. Clean Voice Guidance / Silent Subtitle Toggle (readable over #FFFFFF bright ceilings!)
            Button {
                viewModel.noteUserInteraction()
                FuguangHapticsEngine.shared.playFilmRollDetent()
                withAnimation(.snappy(duration: 0.18)) {
                    viewModel.environmentPolicy = (viewModel.environmentPolicy == .privateStudio) ? .publicSpace : .privateStudio
                }
            } label: {
                if isActiveOrPaused {
                    Image(systemName: viewModel.environmentPolicy == .privateStudio ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(viewModel.environmentPolicy == .privateStudio ? .white : Color("AccentColor"))
                        .frame(width: 40, height: 40)
                        .background(studioFrostedCircleBackground)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: viewModel.environmentPolicy == .privateStudio ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text(viewModel.environmentPolicy == .privateStudio ? "语音指导" : "静音字幕")
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(viewModel.environmentPolicy == .privateStudio ? .white : Color("AccentColor"))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 38)
                    .background(studioFrostedCapsuleBackground)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换语音指导与静音字幕模式")

            // 3. Subtle Persistent Active Look Badge during shooting (clamped so 393pt never overflows even with Flow 2 Pro!)
            if isActiveOrPaused, let look = snapshot.activeLookLabel, !look.isEmpty {
                let compactLook = snapshot.actuatorMode.isGimbalConnected
                    ? String(look.split(separator: "·").first ?? Substring(look)).trimmingCharacters(in: .whitespaces)
                    : look
                HStack(spacing: 4) {
                    Image(systemName: "film")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Color("AccentColor"))
                    Text(compactLook)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .padding(.horizontal, 9)
                .frame(maxWidth: snapshot.actuatorMode.isGimbalConnected ? 84 : 100, minHeight: 34)
                .background(studioFrostedCapsuleBackground)
                .transition(.scale(scale: 0.92).combined(with: .opacity))
            }

            Spacer(minLength: 4)

            // 4. Right Controls: max 2-3 clean 44×44 buttons (zero 393pt overflow!)
            if isActiveOrPaused && viewModel.isUsingQwenRealtime && snapshot.isRunning {
                Button {
                    viewModel.toggleMicMute()
                } label: {
                    Image(systemName: viewModel.isMicMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(viewModel.isMicMuted ? .red : emerald)
                        .frame(width: 40, height: 40)
                        .background(studioFrostedCircleBackground)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(viewModel.isMicMuted ? "取消静音麦克风" : "静音麦克风")
            }

            // Flip Lens Button (`44×44`)
            Button {
                FuguangHapticsEngine.shared.playFilmRollDetent()
                Task { await viewModel.flipCamera() }
            } label: {
                if isActiveOrPaused {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(studioFrostedCircleBackground)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath.camera")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(viewModel.isRearCamera ? "后置" : "前置")
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .frame(minHeight: 38)
                    .background(studioFrostedCapsuleBackground)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(viewModel.isRearCamera ? "当前后置镜头，点按切换前置" : "当前前置镜头，点按切换后置")

            if isActiveOrPaused {
                Button {
                    Task { await viewModel.togglePauseResume() }
                } label: {
                    Image(systemName: snapshot.phase == .paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(snapshot.phase == .paused ? Color("AccentColor") : .white)
                        .frame(width: 40, height: 40)
                        .background(studioFrostedCircleBackground)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(snapshot.phase == .paused ? "继续拍摄" : "暂停拍摄")
            } else {
                Button {
                    viewModel.noteUserInteraction()
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(studioFrostedCircleBackground)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开设置")
            }
        }
    }

    // MARK: - Adaptive Bottom Studio Console (Foolproof 1-Tap Idle / Clean Active Console)

    @ViewBuilder
    internal func bottomStudioConsole(snapshot: AgentSessionSnapshot) -> some View {
        if snapshot.phase == .idle || snapshot.phase == .finished || snapshot.phase.isError {
            idleLaunchConsole(snapshot: snapshot)
        } else if snapshot.shootingRole == .handheldPhotographer {
            compactHandheldConsole(snapshot: snapshot)
        } else {
            farFieldSoloConsole(snapshot: snapshot)
        }
    }

    private func idleLaunchConsole(snapshot: AgentSessionSnapshot) -> some View {
        VStack(spacing: 12) {
            if case .error(let msg) = snapshot.phase, !msg.isEmpty {
                Text(msg)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.red.opacity(0.88), in: Capsule())
                    .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
            }

            // Minimal 2-Way Role Pill (`拍自己 | 帮人拍`) — flips lens automatically on tap (`VETO-5`)!
            HStack(spacing: 4) {
                ForEach(AgentStudioViewModel.IdleShootIntent.allCases, id: \.self) { intent in
                    let isSelected = viewModel.idleShootIntent == intent
                    Button {
                        FuguangHapticsEngine.shared.playFilmRollDetent()
                        Task { await viewModel.selectIdleShootIntent(intent) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: intent == .solo ? "person.fill" : "person.2.fill")
                                .font(.system(size: 11.5, weight: .bold))
                            Text(intent.rawValue)
                                .font(.system(size: 13, weight: .bold))
                        }
                        .foregroundStyle(isSelected ? .black : .white.opacity(0.88))
                        .padding(.horizontal, 18)
                        .frame(minHeight: 38)
                        .background(isSelected ? Color("AccentColor") : .clear, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)
            .background(studioFrostedCapsuleBackground)

            // ONE Hero Start CTA (or 1-Step Setup CTA when credentials aren't configured yet!)
            HStack(spacing: 10) {
                if viewModel.hasActiveProviderCredentials {
                    Button {
                        FuguangHapticsEngine.shared.playFilmRollDetent()
                        Task { await viewModel.startSelectedIdleShoot() }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .font(.headline.weight(.bold))
                            Text("开始让扶光拍")
                                .font(.headline.weight(.heavy))
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 54)
                        .background(
                            LinearGradient(
                                colors: [Color("AccentColor"), Color(red: 0.99, green: 0.80, blue: 0.36)],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )
                        .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        onOpenSettings()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "key.fill")
                                .font(.subheadline.weight(.bold))
                            Text("1 步配置开启扶光 →")
                                .font(.headline.weight(.heavy))
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 54)
                        .background(
                            LinearGradient(
                                colors: [Color("AccentColor"), Color(red: 0.99, green: 0.80, blue: 0.36)],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )
                        .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if snapshot.capturedCount > 0 {
                    Button {
                        Task { await viewModel.openSummarySafely() }
                    } label: {
                        latestThumbnailStackLabel(snapshot: snapshot, height: 54)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.bottom, 2)
    }

    private func compactHandheldConsole(snapshot: AgentSessionSnapshot) -> some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    phaseBadge(snapshot: snapshot)
                    Spacer(minLength: 0)
                }

                Text(resolvedSubtitleText(snapshot: snapshot))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.88)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(studioFrostedCardBackground(cornerRadius: 16))
            .onTapGesture {
                if !snapshot.isRearCameraBlindMode {
                    viewModel.triggerBargeInVoice()
                }
            }

            activeThreeButtonDeck(snapshot: snapshot, height: 48)
        }
        .padding(.bottom, 2)
    }

    private func farFieldSoloConsole(snapshot: AgentSessionSnapshot) -> some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    phaseBadge(snapshot: snapshot)
                    if let heard = snapshot.latestHeardText, !heard.isEmpty {
                        Text("你：\(heard)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(emerald)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                Text(resolvedSubtitleText(snapshot: snapshot))
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(3)
                    .minimumScaleFactor(0.78)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(studioFrostedCardBackground(cornerRadius: 18))
            .onTapGesture {
                if !snapshot.isRearCameraBlindMode {
                    viewModel.triggerBargeInVoice()
                }
            }

            activeThreeButtonDeck(snapshot: snapshot, height: 54)
        }
        .padding(.bottom, 2)
    }

    // MARK: - Active Shoot 3-Button Deck (`成片 N` | Hero `拍一张` | `收工 (N)` / `结束`)

    private func activeThreeButtonDeck(snapshot: AgentSessionSnapshot, height: CGFloat) -> some View {
        HStack(spacing: 8) {
            // Left: Live Thumbnail Stack (`成片 N`) — ALWAYS pauses audio/mic before opening Summary!
            Button {
                Task { await viewModel.openSummarySafely() }
            } label: {
                latestThumbnailStackLabel(snapshot: snapshot, height: height)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看已拍成片，当前 \(snapshot.capturedCount) 张")

            // Center (Hero): Deterministic Instant Shutter `拍一张` (or Reconnect / Resume when paused)
            if snapshot.phase == .paused {
                let isDropped = viewModel.isUsingQwenRealtime && !viewModel.isRealtimeConnected
                Button {
                    Task { await viewModel.resumePausedSession() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isDropped ? "arrow.clockwise.circle.fill" : "play.fill")
                            .font(.subheadline.weight(.bold))
                        Text(isDropped ? "重新连接" : "继续拍摄")
                            .font(.subheadline.weight(.heavy))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: height)
                    .background(
                        LinearGradient(
                            colors: [Color("AccentColor"), Color(red: 0.99, green: 0.80, blue: 0.36)],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    Task { await viewModel.triggerHeroCapture() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "camera.shutter.button.fill")
                            .font(.subheadline.weight(.bold))
                        Text("拍一张")
                            .font(.subheadline.weight(.heavy))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: height)
                    .background(
                        LinearGradient(
                            colors: [Color("AccentColor"), Color(red: 0.99, green: 0.80, blue: 0.36)],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .shadow(color: .black.opacity(0.42), radius: 8, y: 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(snapshot.phase == .capturing)
                .accessibilityLabel("立即拍一张")
            }

            // Right: Dedicated 1-Tap `收工 (N)` (stops audio & opens Summary) OR `结束` (when 0 shots)
            Button {
                Task { await viewModel.wrapUpAndOpenSummary() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: snapshot.capturedCount > 0 ? "checkmark.circle.fill" : "xmark")
                        .font(.system(size: 13, weight: .bold))
                    Text(snapshot.capturedCount > 0 ? "收工" : "结束")
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                }
                .foregroundStyle(snapshot.capturedCount > 0 ? .black : .white)
                .padding(.horizontal, 14)
                .frame(minWidth: 82, minHeight: height)
                .background(
                    snapshot.capturedCount > 0 ? AnyShapeStyle(emerald) : AnyShapeStyle(Color.black.opacity(0.82)),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(snapshot.capturedCount > 0 ? 0.0 : 0.20), lineWidth: 0.7)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(snapshot.capturedCount > 0 ? "结束本次拍摄并选片" : "结束拍摄")
        }
    }

    private func latestThumbnailStackLabel(snapshot: AgentSessionSnapshot, height: CGFloat) -> some View {
        HStack(spacing: 6) {
            ZStack {
                if let data = snapshot.capturedShots.last?.thumbnailData,
                   let img = UIImage(data: data) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.white.opacity(0.12)
                    Image(systemName: "photo.stack")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.82))
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.7)
            )

            Text("\(snapshot.capturedCount)")
                .font(.subheadline.monospacedDigit().weight(.bold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 11)
        .frame(minWidth: 78, minHeight: height)
        .background(studioFrostedCardBackground(cornerRadius: 16))
        .contentShape(Rectangle())
    }

    // MARK: - Ambient Status Badge & Bright-Room High-Contrast Frosted Surfaces

    private func phaseBadge(snapshot: AgentSessionSnapshot) -> some View {
        let isDisconnected = viewModel.isUsingQwenRealtime && !viewModel.isRealtimeConnected && snapshot.phase == .paused
        let isBusy = snapshot.phase == .thinking || snapshot.phase == .scanning || snapshot.phase == .movingCamera || snapshot.phase == .capturing
        let isListen = viewModel.isListeningForBargeIn || snapshot.phase == .listening

        let tint: Color = {
            if isDisconnected || snapshot.phase.isError { return .red }
            if isListen { return viewModel.isMicMuted ? .orange : emerald }
            if snapshot.phase == .waitingForUser { return cyan }
            return Color("AccentColor")
        }()

        let labelText: String = {
            if isDisconnected { return "连接已断开" }
            if viewModel.isUsingQwenRealtime {
                switch snapshot.phase {
                case .thinking:
                    return snapshot.latestSubtitle.contains("连接") ? "正在连接…" : "正在构思下一张…"
                case .scanning:
                    return "正在看光线构图…"
                case .movingCamera:
                    return "正在调镜头和胶片…"
                case .capturing:
                    return "咔嚓！抓拍中"
                case .speaking:
                    return "扶光正在说"
                case .listening:
                    return viewModel.isMicMuted ? "麦已静音 · 可点「拍一张」" : "直接说话，或点「拍一张」"
                case .paused:
                    return "已暂停"
                default:
                    return snapshot.phase.displayLabel
                }
            }
            return isListen ? "在听你说" : snapshot.phase.displayLabel
        }()

        return HStack(spacing: 5) {
            if isBusy {
                ProgressView()
                    .scaleEffect(0.65)
                    .tint(tint)
            } else if viewModel.isUsingQwenRealtime && isListen && viewModel.isRealtimeConnected && !viewModel.isMicMuted {
                RealtimeMicLevelLeaf(realtimeAudio: viewModel.realtimeAudio, tint: tint)
            } else {
                Circle()
                    .fill(tint)
                    .frame(width: 7, height: 7)
            }
            Text(labelText)
                .font(.caption2.weight(.bold))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(tint.opacity(0.18), in: Capsule())
    }

    private func resolvedSubtitleText(snapshot: AgentSessionSnapshot) -> String {
        let sub = snapshot.latestSubtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if snapshot.phase == .capturing && sub.isEmpty {
            return "咔嚓！正在审片…"
        }
        if !sub.isEmpty { return sub }
        switch snapshot.phase {
        case .scanning: return "正在看光线和背景…"
        case .movingCamera: return "正在调好镜头和胶片…"
        case .capturing: return "咔嚓！正在审片…"
        case .listening: return "直接说话，或点下方「拍一张」"
        case .paused: return "已暂停，随时点继续接着拍。"
        default: return "交给我，正在看画面准备第一张…"
        }
    }

    internal var studioFrostedCapsuleBackground: some View {
        ZStack {
            Capsule().fill(.ultraThinMaterial)
            Capsule().fill(Color.black.opacity(0.74))
        }
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.38), radius: 6, y: 2)
    }

    internal var studioFrostedCircleBackground: some View {
        ZStack {
            Circle().fill(.ultraThinMaterial)
            Circle().fill(Color.black.opacity(0.74))
        }
        .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.38), radius: 6, y: 2)
    }

    internal func studioFrostedCardBackground(cornerRadius: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(Color.black.opacity(0.78))
        }
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6)
        )
        .shadow(color: .black.opacity(0.45), radius: 10, y: 3)
    }
}
