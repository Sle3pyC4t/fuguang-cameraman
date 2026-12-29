import FuguangCore
import SwiftUI

extension AgentStudioView {

    // MARK: - Top Studio Bar (Clean 44×44 HIG Targets)

    internal func topStudioBar(snapshot: AgentSessionSnapshot) -> some View {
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


    // MARK: - Adaptive Bottom Studio Console (Zero-Thinking Idle / 40cm Handheld / 2.5m Solo)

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
            if viewModel.isUsingQwenRealtime {
                Button {
                    viewModel.toggleMicMute()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: viewModel.isMicMuted ? "mic.slash.fill" : "mic.fill")
                            .font(.subheadline.weight(.bold))
                        Text(viewModel.isMicMuted ? "已静音 · 点开麦" : "全双工开麦中")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(viewModel.isMicMuted ? .white : .black)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: height)
                    .background(
                        viewModel.isMicMuted ? Color.red.opacity(0.82) : emerald,
                        in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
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
            }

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
        let isRealtimeActive = viewModel.isUsingQwenRealtime && viewModel.isRealtimeConnected && snapshot.isRunning
        let tint: Color = isListen || (isRealtimeActive && !viewModel.isMicMuted)
            ? emerald
            : (snapshot.phase == .waitingForUser ? cyan : Color("AccentColor"))
        return HStack(spacing: 5) {
            if isRealtimeActive && !viewModel.isMicMuted {
                RealtimeMicLevelLeaf(realtimeAudio: viewModel.realtimeAudio, tint: tint)
            } else if snapshot.phase == .thinking || snapshot.phase == .scanning || snapshot.phase == .movingCamera || snapshot.phase == .capturing {
                ProgressView()
                    .scaleEffect(0.65)
                    .tint(tint)
            } else {
                Circle()
                    .fill(tint)
                    .frame(width: 7, height: 7)
            }
            Text(
                isRealtimeActive
                    ? (viewModel.isMicMuted ? "通义全双工 · 已静音" : "通义全双工 · 随时开口打断")
                    : (isListen ? "在听你说" : snapshot.phase.displayLabel)
            )
            .font(.caption2.weight(.bold))
            .foregroundStyle(tint)
            .lineLimit(1)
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

    internal var dockKitNFCTipBanner: some View {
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

    internal var resumePausedBanner: some View {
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

    internal var missingAPIKeyBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.fill")
                .foregroundStyle(Color("AccentColor"))
            Text(
                viewModel.settings.agentBrainProvider == .qwenOmniRealtime
                    ? "请先配置百炼 API Key 与业务空间 ID 以开启通义实时摄影师"
                    : "请先配置 DeepSeek AI 密钥以开启 AI 摄影师"
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(2)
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
        .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color("AccentColor").opacity(0.65), lineWidth: 0.9))
    }

    internal func blindRearAutoDimShield(snapshot: AgentSessionSnapshot) -> some View {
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
internal struct ShootPlanChecklistCard: View {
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

// MARK: - Isolated <=15Hz Mic Level Leaf (Zero Parent AgentStudioView Redraws!)

@MainActor
private struct RealtimeMicLevelLeaf: View {
    @ObservedObject var realtimeAudio: RealtimeAudioEngine
    let tint: Color

    var body: some View {
        let clamped = CGFloat(min(max(realtimeAudio.micAudioLevel, 0.08), 1.0))
        HStack(spacing: 2) {
            Capsule().fill(tint).frame(width: 2.2, height: max(4, 10 * clamped * 0.7))
            Capsule().fill(tint).frame(width: 2.2, height: max(5, 13 * clamped))
            Capsule().fill(tint).frame(width: 2.2, height: max(4, 10 * clamped * 0.8))
        }
        .frame(height: 13)
        .animation(.easeOut(duration: 0.08), value: realtimeAudio.micAudioLevel)
    }
}
