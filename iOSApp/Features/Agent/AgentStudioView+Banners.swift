import FuguangCore
import SwiftUI
@preconcurrency import UIKit

extension AgentStudioView {

    // MARK: - Live "AI 正在调相机" Action Toast & Polaroid Capture Pop-In (`VETO-6`)

    internal func liveToolToastPill(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "wand.and.stars")
                .font(.caption.weight(.bold))
                .foregroundStyle(Color("AccentColor"))
            Text(message)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(Color.black.opacity(0.84))
            }
        )
        .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.65), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.48), radius: 8, y: 3)
        .allowsHitTesting(false)
    }

    internal func polaroidCapturePopCard(shot: CapturedAgentShot, totalCount: Int) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Color.black
                if let data = shot.thumbnailData, let img = UIImage(data: data) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
            .frame(width: 44, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.8)
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: shot.verdictPassed == true ? "checkmark.seal.fill" : (shot.verdictPassed == false ? "arrow.triangle.2.circlepath.circle.fill" : "camera.shutter.button.fill"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(shot.verdictPassed == true ? emerald : Color("AccentColor"))
                    Text("已拍第 \(max(totalCount, 1)) 张")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                    if let score = shot.criticScore, score > 0 {
                        let outOfTen = score > 10 ? max(1, min(10, Int((Double(score) / 10.0).rounded()))) : score
                        Text("\(outOfTen)/10")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(shot.verdictPassed == true ? emerald : Color("AccentColor"), in: Capsule())
                    }
                }

                if let reason = shot.verdictReason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
                    Text(reason)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                } else {
                    Text("正在放大看细节审片…")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(studioFrostedCardBackground(cornerRadius: 14))
        .onTapGesture {
            Task { await viewModel.openSummarySafely() }
        }
    }

    // MARK: - Status Banners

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
            Button(isDropped ? "重新连接" : "继续拍摄") {
                Task { await viewModel.resumePausedSession() }
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(Color("AccentColor"), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(studioFrostedCapsuleBackground)
    }

    internal var missingAPIKeyBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.fill")
                .foregroundStyle(Color("AccentColor"))
            Text("只需 1 步配置 AI 密钥，即可开启扶光摄影师")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("去配置") {
                viewModel.showMissingKeyAlert = false
                onOpenSettings()
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(Color("AccentColor"), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(studioFrostedCardBackground(cornerRadius: 14))
    }

    internal func blindRearAutoDimShield(snapshot: AgentSessionSnapshot) -> some View {
        ZStack {
            Color.black.opacity(0.92).ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(Color("AccentColor").opacity(0.75))
                Text("后置高清省电拍摄中")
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
        .background(Color.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.7)
        )
        .shadow(color: .black.opacity(0.55), radius: 12, y: 4)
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
