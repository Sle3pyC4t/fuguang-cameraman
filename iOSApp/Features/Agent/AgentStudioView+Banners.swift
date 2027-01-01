import FuguangCore
import SwiftUI
@preconcurrency import UIKit

extension AgentStudioView {

    // MARK: - Live "AI 正在调相机" Action Toast & Concentric Polaroid Capture Pop-In

    internal func liveToolToastPill(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "wand.and.stars")
                .font(.caption.weight(.semibold))
                .foregroundStyle(FuguangColor.brassGold)
            Text(message)
                .font(.caption.weight(.semibold))
                .tracking(0.2)
                .foregroundStyle(FuguangColor.ivoryShutter)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .fuguangGlassCapsule(accent: FuguangColor.brassGold, strokeWidth: FuguangMetric.hairline)
        .allowsHitTesting(false)
    }

    /// Concentric Polaroid confirmation card (`outer 16`, `pad 8`, `inner thumbnail 8`, hairline score stamp).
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
                    .strokeBorder(FuguangColor.specularHairline, lineWidth: FuguangMetric.hairline)
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: shot.verdictPassed == true ? "checkmark.seal.fill" : (shot.verdictPassed == false ? "arrow.triangle.2.circlepath.circle.fill" : "camera.aperture"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(shot.verdictPassed == true ? opticalJade : FuguangColor.brassGold)
                    Text("已拍第 \(max(totalCount, 1)) 张")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(FuguangColor.ivoryShutter)
                    if let score = shot.criticScore, score > 0 {
                        let outOfTen = score > 10 ? max(1, min(10, Int((Double(score) / 10.0).rounded()))) : score
                        let stampAccent = shot.verdictPassed == true ? opticalJade : FuguangColor.brassGold
                        Text("\(outOfTen)/10")
                            .font(FuguangFont.opticalReadout(size: 10, weight: .semibold))
                            .foregroundStyle(stampAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(stampAccent.opacity(0.14), in: Capsule())
                            .overlay(Capsule().strokeBorder(stampAccent.opacity(0.55), lineWidth: FuguangMetric.hairline))
                    }
                }

                if let reason = shot.verdictReason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
                    Text(reason)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(FuguangColor.ivoryShutter.opacity(0.84))
                        .lineLimit(1)
                } else {
                    Text("正在放大看细节审片…")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(FuguangColor.ivoryShutter.opacity(0.68))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(8)
        .fuguangGlassCard(cornerRadius: 16)
        .onTapGesture {
            Task { await viewModel.openSummarySafely() }
        }
    }

    // MARK: - Status Banners (44pt HIG Targets + Specular Obsidian Glass)

    internal var resumePausedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "pause.circle.fill")
                .foregroundStyle(FuguangColor.brassGold)
            Text("上次拍摄已保留（\(viewModel.snapshot.capturedCount) 张）")
                .font(.caption.weight(.medium))
                .foregroundStyle(FuguangColor.ivoryShutter)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("继续拍摄") {
                Task { await viewModel.resumePausedSession() }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(FuguangColor.brassGold)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(FuguangColor.brassGold.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(FuguangColor.brassGold.opacity(0.65), lineWidth: FuguangMetric.hairline))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .buttonStyle(FuguangTactileButtonStyle())
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .fuguangGlassCapsule(accent: FuguangColor.brassGold, strokeWidth: FuguangMetric.hairline)
    }

    internal var missingAPIKeyBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.fill")
                .foregroundStyle(FuguangColor.brassGold)
            Text("只需 1 步配置 AI 密钥，即可开启扶光摄影师")
                .font(.caption.weight(.medium))
                .foregroundStyle(FuguangColor.ivoryShutter)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("去配置") {
                viewModel.showMissingKeyAlert = false
                onOpenSettings()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(FuguangColor.brassGold)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(FuguangColor.brassGold.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(FuguangColor.brassGold.opacity(0.65), lineWidth: FuguangMetric.hairline))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .buttonStyle(FuguangTactileButtonStyle())
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .fuguangGlassCard(cornerRadius: 16, accent: FuguangColor.brassGold, strokeWidth: FuguangMetric.hairline)
    }

    internal func blindRearAutoDimShield(snapshot: AgentSessionSnapshot) -> some View {
        ZStack {
            FuguangColor.obsidianCanvas.opacity(0.94).ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(FuguangColor.brassGold.opacity(0.80))
                Text("后置高清省电拍摄中")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(FuguangColor.ivoryShutter.opacity(0.88))
                Text(snapshot.phase.displayLabel)
                    .font(FuguangFont.microLabel)
                    .tracking(0.4)
                    .foregroundStyle(opticalJade)
                Text("轻滑屏幕恢复实时预览")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.45))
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
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FuguangColor.ivoryShutter)
                        .lineLimit(1)
                    if !plan.roomNotes.isEmpty {
                        Text(plan.roomNotes)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 6)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.82))
                        .fuguangGlassCircle(size: 28)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(FuguangTactileButtonStyle())
            }

            VStack(spacing: 6) {
                ForEach(plan.shots) { shot in
                    HStack(alignment: .top, spacing: 8) {
                        Text(shot.status.symbol)
                            .font(.caption)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(shot.title.isEmpty ? "计划画面" : shot.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(FuguangColor.ivoryShutter)
                            if let critique = shot.critique, !critique.isEmpty {
                                Text(critique)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.70))
                                    .lineLimit(1)
                            } else if !shot.directionNote.isEmpty {
                                Text(shot.directionNote)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.60))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(14)
        .fuguangGlassCard(cornerRadius: 16)
    }
}

// MARK: - Isolated 5-Bar Harmonic Optical Mic Meter & Live STT Leaf (Zero Parent Redraws!)

@MainActor
internal struct SpeechMicLevelLeaf: View {
    @ObservedObject var speechRecognizer: SpeechCommandRecognizer
    let tint: Color

    private let weights: [CGFloat] = [0.55, 0.85, 1.0, 0.82, 0.58]

    var body: some View {
        let clamped = CGFloat(min(max(speechRecognizer.audioLevel, 0.08), 1.0))
        HStack(spacing: 2) {
            ForEach(Array(weights.enumerated()), id: \.offset) { _, weight in
                Capsule()
                    .fill(tint)
                    .frame(width: 2.0, height: max(3.5, 12.0 * clamped * weight))
            }
        }
        .frame(height: 12)
        .animation(.easeOut(duration: 0.08), value: speechRecognizer.audioLevel)
    }
}

@MainActor
internal struct StudioVoiceListeningLeaf: View {
    @ObservedObject var voiceDirector: FuguangVoiceDirector
    let accent: Color
    let onTapToFinish: () -> Void

    var body: some View {
        let transcript = voiceDirector.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        Button(action: onTapToFinish) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)

                SpeechMicLevelLeaf(
                    speechRecognizer: voiceDirector.speechRecognizer,
                    tint: accent
                )

                Text(transcript.isEmpty ? "正在听你说… 点此结束" : "你：\(transcript)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(FuguangColor.ivoryShutter)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .fuguangGlassCapsule(accent: accent, strokeWidth: FuguangMetric.hairline)
            .contentShape(Capsule())
        }
        .buttonStyle(FuguangTactileButtonStyle())
        .padding(.horizontal, 24)
        .accessibilityLabel("结束语音输入并发送")
    }
}
