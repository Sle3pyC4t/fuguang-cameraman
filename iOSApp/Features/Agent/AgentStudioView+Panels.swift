import FuguangCore
import SwiftUI
@preconcurrency import UIKit

extension AgentStudioView {

    // MARK: - Top Studio Bar (Unified 36pt Obsidian Glass Inside 44pt HIG Targets)

    internal func topStudioBar(snapshot: AgentSessionSnapshot) -> some View {
        let isActiveOrPaused = snapshot.isRunning || snapshot.phase == .paused
        return HStack(spacing: 6) {
            // 1. Refined Obsidian-Jade Gimbal Pill ONLY when Flow 2 Pro is physically connected (ZERO solid neon block!)
            if snapshot.actuatorMode.isGimbalConnected {
                HStack(spacing: 5) {
                    Image(systemName: "link")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(opticalJade)
                    Text(snapshot.actuatorMode.shortAccessoryName ?? "Flow 2 Pro")
                        .font(FuguangFont.microLabel)
                        .foregroundStyle(FuguangColor.ivoryShutter)
                        .lineLimit(1)
                }
                .padding(.horizontal, 11)
                .frame(height: FuguangMetric.controlBarHeight)
                .fuguangGlassCapsule(accent: opticalJade, strokeWidth: FuguangMetric.activeStroke)
                .frame(minHeight: 44)
            }

            // 2. Clean Voice Guidance / Silent Subtitle Toggle (36pt unified obsidian glass)
            Button {
                viewModel.noteUserInteraction()
                FuguangHapticsEngine.shared.playFilmRollDetent()
                withAnimation(FuguangMotion.opticalSnap) {
                    viewModel.environmentPolicy = (viewModel.environmentPolicy == .privateStudio) ? .publicSpace : .privateStudio
                }
            } label: {
                let isSilent = viewModel.environmentPolicy == .publicSpace
                if isActiveOrPaused {
                    Image(systemName: isSilent ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isSilent ? FuguangColor.brassGold : FuguangColor.ivoryShutter)
                        .fuguangGlassCircle(
                            size: FuguangMetric.controlBarHeight,
                            accent: isSilent ? FuguangColor.brassGold : nil
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: isSilent ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 12, weight: .medium))
                        Text(isSilent ? "静音字幕" : "语音指导")
                            .font(FuguangFont.microLabel)
                            .tracking(0.3)
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSilent ? FuguangColor.brassGold : FuguangColor.ivoryShutter)
                    .padding(.horizontal, 12)
                    .frame(height: FuguangMetric.controlBarHeight)
                    .fuguangGlassCapsule(accent: isSilent ? FuguangColor.brassGold : nil)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(FuguangTactileButtonStyle())
            .accessibilityLabel("切换语音指导与静音字幕模式")

            // 3. Persistent Active Look Badge during shooting (36pt obsidian glass, clamped for 393pt!)
            if isActiveOrPaused, let look = snapshot.activeLookLabel, !look.isEmpty {
                let compactLook = snapshot.actuatorMode.isGimbalConnected
                    ? String(look.split(separator: "·").first ?? Substring(look)).trimmingCharacters(in: .whitespaces)
                    : look
                HStack(spacing: 4) {
                    Image(systemName: "film")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(FuguangColor.brassGold)
                    Text(compactLook)
                        .font(FuguangFont.microLabel)
                        .foregroundStyle(FuguangColor.ivoryShutter)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: snapshot.actuatorMode.isGimbalConnected ? 84 : 100, minHeight: FuguangMetric.controlBarHeight)
                .fuguangGlassCapsule()
                .transition(.scale(scale: 0.94).combined(with: .opacity))
            }

            Spacer(minLength: 4)

            // 4. Right Controls: unified 36pt obsidian circles inside 44×44 HIG targets
            if isActiveOrPaused && viewModel.isUsingQwenRealtime && snapshot.isRunning {
                Button {
                    viewModel.toggleMicMute()
                } label: {
                    Image(systemName: viewModel.isMicMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(viewModel.isMicMuted ? FuguangColor.opticalCrimson : opticalJade)
                        .fuguangGlassCircle(
                            size: FuguangMetric.controlBarHeight,
                            accent: viewModel.isMicMuted ? FuguangColor.opticalCrimson : nil
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(FuguangTactileButtonStyle())
                .accessibilityLabel(viewModel.isMicMuted ? "取消静音麦克风" : "静音麦克风")
            }

            // Flip Lens Button (`36pt` visual inside `44pt` target)
            Button {
                FuguangHapticsEngine.shared.playFilmRollDetent()
                Task { await viewModel.flipCamera() }
            } label: {
                if isActiveOrPaused {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(FuguangColor.ivoryShutter)
                        .fuguangGlassCircle(size: FuguangMetric.controlBarHeight)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath.camera")
                            .font(.system(size: 12, weight: .medium))
                        Text(viewModel.isRearCamera ? "后置" : "前置")
                            .font(FuguangFont.microLabel)
                            .tracking(0.3)
                            .lineLimit(1)
                    }
                    .foregroundStyle(FuguangColor.ivoryShutter)
                    .padding(.horizontal, 12)
                    .frame(height: FuguangMetric.controlBarHeight)
                    .fuguangGlassCapsule()
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(FuguangTactileButtonStyle())
            .accessibilityLabel(viewModel.isRearCamera ? "当前后置镜头，点按切换前置" : "当前前置镜头，点按切换后置")

            if isActiveOrPaused {
                Button {
                    Task { await viewModel.togglePauseResume() }
                } label: {
                    Image(systemName: snapshot.phase == .paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(snapshot.phase == .paused ? FuguangColor.brassGold : FuguangColor.ivoryShutter)
                        .fuguangGlassCircle(
                            size: FuguangMetric.controlBarHeight,
                            accent: snapshot.phase == .paused ? FuguangColor.brassGold : nil
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(FuguangTactileButtonStyle())
                .accessibilityLabel(snapshot.phase == .paused ? "继续拍摄" : "暂停拍摄")
            } else {
                Button {
                    viewModel.noteUserInteraction()
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(FuguangColor.ivoryShutter)
                        .fuguangGlassCircle(size: FuguangMetric.controlBarHeight)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(FuguangTactileButtonStyle())
                .accessibilityLabel("打开设置")
            }
        }
    }

    // MARK: - Adaptive Bottom Studio Console (Single Satin-Brass Focal CTA on Idle / Leica 3-Column Deck Active)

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
                    .foregroundStyle(FuguangColor.ivoryShutter)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .fuguangGlassCapsule(accent: FuguangColor.opticalCrimson, strokeWidth: FuguangMetric.activeStroke)
            }

            // Minimal 2-Way Role Selector (`拍自己 | 帮人拍`) — obsidian-ivory frosted glass (NO solid yellow fill!)
            HStack(spacing: 2) {
                ForEach(AgentStudioViewModel.IdleShootIntent.allCases, id: \.self) { intent in
                    let isSelected = viewModel.idleShootIntent == intent
                    Button {
                        FuguangHapticsEngine.shared.playFilmRollDetent()
                        Task { await viewModel.selectIdleShootIntent(intent) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: intent == .solo ? "person.fill" : "person.2.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text(intent.rawValue)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                .tracking(0.3)
                        }
                        .foregroundStyle(isSelected ? FuguangColor.brassGold : Color.white.opacity(0.68))
                        .padding(.horizontal, 17)
                        .frame(height: 36)
                        .background(
                            isSelected ? Color.white.opacity(0.14) : Color.clear,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                isSelected ? FuguangColor.brassGold.opacity(0.68) : Color.clear,
                                lineWidth: FuguangMetric.hairline
                            )
                        )
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(FuguangTactileButtonStyle())
                }
            }
            .padding(.horizontal, 3)
            .fuguangGlassCapsule()

            // Centered Sculpted Satin-Brass Hero CTA — the ONLY solid brass element on launch!
            HStack(spacing: 12) {
                if snapshot.capturedCount > 0 {
                    Button {
                        Task { await viewModel.openSummarySafely() }
                    } label: {
                        mattedThumbnailStackButton(snapshot: snapshot)
                    }
                    .buttonStyle(FuguangTactileButtonStyle())
                    .accessibilityLabel("查看已拍成片，当前 \(snapshot.capturedCount) 张")
                }

                if viewModel.hasActiveProviderCredentials {
                    Button {
                        FuguangHapticsEngine.shared.playFilmRollDetent()
                        Task { await viewModel.startSelectedIdleShoot() }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "camera.aperture")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(FuguangColor.brassGold)
                                .frame(width: 28, height: 28)
                                .background(FuguangColor.obsidianCanvas.opacity(0.86), in: Circle())

                            Text("开始让扶光拍")
                                .font(.system(size: 15.5, weight: .bold))
                                .tracking(0.5)
                                .foregroundStyle(FuguangColor.obsidianCanvas)
                        }
                        .frame(maxWidth: 268)
                        .frame(height: 52)
                        .background(FuguangColor.brassSheen, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.55), Color.clear],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: FuguangMetric.hairline
                            )
                        )
                        .shadow(color: FuguangColor.brassGold.opacity(0.28), radius: 14, y: 4)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(FuguangTactileButtonStyle())
                } else {
                    Button {
                        onOpenSettings()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "key.fill")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(FuguangColor.obsidianCanvas)
                            Text("1 步配置开启扶光")
                                .font(.system(size: 15.5, weight: .bold))
                                .tracking(0.4)
                                .foregroundStyle(FuguangColor.obsidianCanvas)
                        }
                        .frame(maxWidth: 268)
                        .frame(height: 52)
                        .background(FuguangColor.brassSheen, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.55), Color.clear],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: FuguangMetric.hairline
                            )
                        )
                        .shadow(color: FuguangColor.brassGold.opacity(0.28), radius: 14, y: 4)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(FuguangTactileButtonStyle())
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.bottom, 4)
    }

    private func compactHandheldConsole(snapshot: AgentSessionSnapshot) -> some View {
        VStack(spacing: 12) {
            // Cinema-grade floating subtitle card (translucent obsidian glass, architectural SF Pro)
            VStack(alignment: .leading, spacing: 5) {
                minimalStatusHeader(snapshot: snapshot)

                Text(resolvedSubtitleText(snapshot: snapshot))
                    .font(FuguangFont.cinemaSubtitle(large: false))
                    .foregroundStyle(FuguangColor.ivoryShutter)
                    .lineLimit(2)
                    .minimumScaleFactor(0.88)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fuguangGlassCard(cornerRadius: 16)
            .onTapGesture {
                if !snapshot.isRearCameraBlindMode {
                    viewModel.triggerBargeInVoice()
                }
            }

            leicaThreeColumnActiveDeck(snapshot: snapshot, shutterDiameter: 64)
        }
        .padding(.bottom, 4)
    }

    private func farFieldSoloConsole(snapshot: AgentSessionSnapshot) -> some View {
        VStack(spacing: 14) {
            // Far-field cinema subtitle card (SF Pro Display — ZERO bubbly .rounded!)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    minimalStatusHeader(snapshot: snapshot)
                    if let heard = snapshot.latestHeardText, !heard.isEmpty {
                        Text("你：\(heard)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(opticalJade.opacity(0.92))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                Text(resolvedSubtitleText(snapshot: snapshot))
                    .font(FuguangFont.cinemaSubtitle(large: true))
                    .foregroundStyle(FuguangColor.ivoryShutter)
                    .lineLimit(3)
                    .minimumScaleFactor(0.80)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fuguangGlassCard(cornerRadius: 18)
            .onTapGesture {
                if !snapshot.isRearCameraBlindMode {
                    viewModel.triggerBargeInVoice()
                }
            }

            leicaThreeColumnActiveDeck(snapshot: snapshot, shutterDiameter: 70)
        }
        .padding(.bottom, 4)
    }

    // MARK: - Symmetric Leica 3-Column Active Deck (Matted Thumbnail | Sculpted Shutter Orb | Obsidian Glass `收工`)

    private func leicaThreeColumnActiveDeck(snapshot: AgentSessionSnapshot, shutterDiameter: CGFloat) -> some View {
        let orbMode: FuguangSculptedShutterOrb.Mode = {
            if snapshot.phase == .paused {
                let isDropped = viewModel.isUsingQwenRealtime && !viewModel.isRealtimeConnected
                return isDropped ? .reconnect : .resume
            }
            return .capture(isBusy: snapshot.phase == .capturing)
        }()

        return HStack(spacing: 0) {
            // Left: 48×48 Crisp Matted Print Thumbnail with quiet tabular count badge
            HStack {
                Button {
                    Task { await viewModel.openSummarySafely() }
                } label: {
                    mattedThumbnailStackButton(snapshot: snapshot)
                }
                .buttonStyle(FuguangTactileButtonStyle())
                .accessibilityLabel("查看已拍成片，当前 \(snapshot.capturedCount) 张")
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)

            // Center: Machined Leica Double-Bezel Sculpted Shutter Orb (`拍一张` / `继续` / `重连`)
            FuguangSculptedShutterOrb(diameter: shutterDiameter, mode: orbMode) {
                if snapshot.phase == .paused {
                    Task { await viewModel.resumePausedSession() }
                } else {
                    Task { await viewModel.triggerHeroCapture() }
                }
            }
            .disabled(snapshot.phase == .capturing)
            .accessibilityLabel(snapshot.phase == .paused ? "恢复拍摄" : "立即拍一张")

            // Right: Refined Obsidian Glass `收工` / `结束` Capsule (ZERO neon-green block!)
            HStack {
                Spacer(minLength: 0)
                Button {
                    Task { await viewModel.wrapUpAndOpenSummary() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: snapshot.capturedCount > 0 ? "checkmark" : "xmark")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(snapshot.capturedCount > 0 ? FuguangColor.brassGold : Color.white.opacity(0.76))
                        Text(snapshot.capturedCount > 0 ? "收工" : "结束")
                            .font(.system(size: 13, weight: .semibold))
                            .tracking(0.3)
                            .foregroundStyle(snapshot.capturedCount > 0 ? FuguangColor.ivoryShutter : Color.white.opacity(0.84))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 16)
                    .frame(minWidth: 78, minHeight: 44)
                    .fuguangGlassCapsule(
                        accent: snapshot.capturedCount > 0 ? FuguangColor.brassGold : nil,
                        strokeWidth: snapshot.capturedCount > 0 ? FuguangMetric.activeStroke : FuguangMetric.hairline
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(FuguangTactileButtonStyle())
                .accessibilityLabel(snapshot.capturedCount > 0 ? "结束本次拍摄并选片" : "结束拍摄")
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 6)
    }

    private func mattedThumbnailStackButton(snapshot: AgentSessionSnapshot) -> some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                if let data = snapshot.capturedShots.last?.thumbnailData,
                   let img = UIImage(data: data) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    FuguangColor.obsidianSurface.opacity(0.85)
                    Image(systemName: "photo.stack")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(FuguangColor.ivoryShutter.opacity(0.70))
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(FuguangColor.specularHairline, lineWidth: FuguangMetric.hairline)
            )
            .shadow(color: .black.opacity(0.40), radius: 8, y: 2)

            if snapshot.capturedCount > 0 {
                Text("\(snapshot.capturedCount)")
                    .font(FuguangFont.opticalReadout(size: 10, weight: .bold))
                    .foregroundStyle(FuguangColor.obsidianCanvas)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(FuguangColor.brassGold, in: Capsule())
                    .offset(x: 6, y: -5)
            }
        }
        .frame(width: 52, height: 52)
        .contentShape(Rectangle())
    }

    // MARK: - Minimalist Quiet Status Header (5pt Breathing Dot / 5-Bar Meter + Tracked Label)

    private func minimalStatusHeader(snapshot: AgentSessionSnapshot) -> some View {
        let isDisconnected = viewModel.isUsingQwenRealtime && !viewModel.isRealtimeConnected && snapshot.phase == .paused
        let isBusy = snapshot.phase == .thinking || snapshot.phase == .scanning || snapshot.phase == .movingCamera || snapshot.phase == .capturing
        let isListen = viewModel.isListeningForBargeIn || snapshot.phase == .listening

        let tint: Color = {
            if isDisconnected || snapshot.phase.isError { return FuguangColor.opticalCrimson }
            if isListen { return viewModel.isMicMuted ? FuguangColor.opticalAmber : opticalJade }
            if snapshot.phase == .waitingForUser { return cyan }
            return FuguangColor.brassGold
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
                    return "抓拍中"
                case .speaking:
                    return "扶光指导中"
                case .listening:
                    return viewModel.isMicMuted ? "麦已静音 · 点快门直接拍" : "随时开口，或点快门拍一张"
                case .paused:
                    return "已暂停"
                default:
                    return snapshot.phase.displayLabel
                }
            }
            return isListen ? "在听你说" : snapshot.phase.displayLabel
        }()

        return HStack(spacing: 6) {
            if isBusy {
                ProgressView()
                    .scaleEffect(0.60)
                    .tint(tint)
            } else if viewModel.isUsingQwenRealtime && isListen && viewModel.isRealtimeConnected && !viewModel.isMicMuted {
                RealtimeMicLevelLeaf(realtimeAudio: viewModel.realtimeAudio, tint: tint)
            } else {
                Circle()
                    .fill(tint)
                    .frame(width: 5, height: 5)
            }
            Text(labelText)
                .font(FuguangFont.microLabel)
                .tracking(0.3)
                .foregroundStyle(tint.opacity(0.95))
                .lineLimit(1)
        }
    }

    private func resolvedSubtitleText(snapshot: AgentSessionSnapshot) -> String {
        let sub = snapshot.latestSubtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if snapshot.phase == .capturing && sub.isEmpty {
            return "正在审片…"
        }
        if !sub.isEmpty { return sub }
        switch snapshot.phase {
        case .scanning: return "正在看光线和背景…"
        case .movingCamera: return "正在调好镜头和胶片…"
        case .capturing: return "正在审片…"
        case .listening: return "直接说话，或轻按下方快门"
        case .paused: return "已暂停，随时点继续接着拍。"
        default: return "交给我，正在看画面准备第一张…"
        }
    }
}
