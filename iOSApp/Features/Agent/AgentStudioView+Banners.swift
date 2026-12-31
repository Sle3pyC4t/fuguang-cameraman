import FuguangCore
import SwiftUI

extension AgentStudioView {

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
        let isDropped = viewModel.isUsingQwenRealtime && !viewModel.isRealtimeConnected
        return HStack(spacing: 10) {
            Image(systemName: isDropped ? "wifi.exclamationmark" : "pause.circle.fill")
                .foregroundStyle(isDropped ? .red : Color("AccentColor"))
            Text(
                isDropped
                    ? "连接已断开，已拍成片已保留（\(viewModel.snapshot.capturedCount) 张）"
                    : "上次拍摄已保留（\(viewModel.snapshot.capturedCount) 张）"
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            Spacer(minLength: 4)
            Button(isDropped ? "重新连接" : "继续上次拍摄") {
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
        .overlay(Capsule().strokeBorder((isDropped ? Color.red : Color("AccentColor")).opacity(0.65), lineWidth: 0.9))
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
internal struct RealtimeMicLevelLeaf: View {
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
