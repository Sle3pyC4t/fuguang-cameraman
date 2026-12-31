import FuguangCore
import SwiftUI
@preconcurrency import UIKit

/// V4.0 Autonomous Wrap & Curation Gallery (`AI 摄影师成片精选`):
///
/// Shown automatically when `AgentSessionSnapshot.phase == .finished` or on tapping `成片 (N)`:
/// - Presents the Agent's confident wrap-up summary and curated `topShots` in museum-matted cards
///   with sharp verdict badges (`✅ 通过：...`) and 1-tap `进暗房 · 一拍三境`.
/// - Includes an expandable `已淘汰重拍` drawer showing WHY the Agent rejected imperfect takes.
/// - Offers `不满意，继续补拍` (resumes the continuous conversation with 100% session memory intact)
///   and `完成收工`.
@MainActor
public struct AgentShootSummarySheet: View {
    public let snapshot: AgentSessionSnapshot
    public let onOpenInDarkroom: (CapturedAgentShot) -> Void
    public let onContinueRetake: (String?) -> Void
    public let onFinishAndClose: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showRejectedShots: Bool = false
    @State private var selectedWinnerID: String?

    public init(
        snapshot: AgentSessionSnapshot,
        onOpenInDarkroom: @escaping (CapturedAgentShot) -> Void,
        onContinueRetake: @escaping (String?) -> Void,
        onFinishAndClose: @escaping () -> Void
    ) {
        self.snapshot = snapshot
        self.onOpenInDarkroom = onOpenInDarkroom
        self.onContinueRetake = onContinueRetake
        self.onFinishAndClose = onFinishAndClose
        _selectedWinnerID = State(initialValue: snapshot.topShots.first?.shotID ?? snapshot.capturedShots.first?.shotID)
    }

    private var winningShots: [CapturedAgentShot] {
        let curated = snapshot.topShots
        if !curated.isEmpty { return curated }
        let nonRejected = snapshot.capturedShots.filter { $0.verdictPassed != false }
        return nonRejected.isEmpty ? snapshot.capturedShots : nonRejected
    }

    private var rejectedShots: [CapturedAgentShot] {
        snapshot.rejectedShots
    }

    private let emerald = Color(red: 0.28, green: 0.90, blue: 0.56)

    public var body: some View {
        NavigationStack {
            ZStack {
                Color(white: 0.05).ignoresSafeArea()

                VStack(spacing: 0) {
                    ScrollView {
                        VStack(spacing: 16) {
                            wrapSummaryCard

                            if winningShots.isEmpty {
                                emptyCapturesView
                            } else {
                                winnersSection
                            }

                            if !rejectedShots.isEmpty {
                                rejectedShotsSection
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 20)
                    }

                    bottomActionDock
                }
            }
            .navigationTitle("AI 摄影师成片精选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        dismiss()
                    }
                    .foregroundStyle(.white.opacity(0.9))
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Wrap Summary Card

    private var wrapSummaryCard: some View {
        let hasShots = !winningShots.isEmpty
        let allSavedToPhotos = hasShots && winningShots.allSatisfy { $0.phAssetLocalID != nil }
        let badgeIcon = hasShots ? (allSavedToPhotos ? "checkmark.circle.fill" : "exclamationmark.triangle.fill") : "photo.on.rectangle"
        let badgeColor = hasShots ? (allSavedToPhotos ? emerald : Color("AccentColor")) : Color.white.opacity(0.68)
        let badgeText = hasShots
            ? (allSavedToPhotos ? "✓ 精选已自动存入系统相册" : "未开启相册权限，请前往设置授权保存")
            : "暂未拍到成片"
        return VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: badgeIcon)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(badgeColor)
                    Text(badgeText)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(badgeColor)
                    Spacer()
                    Text("精选 \(winningShots.count) 张 · 共拍 \(snapshot.capturedCount) 张")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.72))
                }

            let summaryText: String = {
                if let wrap = snapshot.wrapSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !wrap.isEmpty {
                    return wrap
                }
                if let goal = snapshot.shootPlan?.missionGoal, !goal.isEmpty {
                    return "围绕「\(goal)」已完成拍摄，下面是我为你挑出状态和光线最在线的成片。"
                }
                return "这组已经挑出表现最稳的成片，点任意一张即可一键洗三版大片。"
            }()

            Text(summaryText)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)

            if let plan = snapshot.shootPlan, plan.totalCount > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "checklist")
                        .font(.caption2)
                        .foregroundStyle(emerald)
                    Text("拍摄计划：\(plan.passedCount)/\(plan.totalCount) 通过")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.78))
                    if !plan.targetStyle.isEmpty {
                        Text("· \(plan.targetStyle)")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color("AccentColor").opacity(0.45), lineWidth: 0.9)
        )
    }

    // MARK: - Curated Winning Shots Carousel

    private var winnersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("精选成片")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                Text("左右滑动浏览")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
            }

            TabView(selection: Binding(
                get: { selectedWinnerID ?? winningShots.first?.shotID ?? "" },
                set: { selectedWinnerID = $0 }
            )) {
                ForEach(Array(winningShots.enumerated()), id: \.element.shotID) { idx, shot in
                    winnerCard(shot: shot, index: idx, total: winningShots.count)
                        .tag(shot.shotID)
                        .padding(.horizontal, 2)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: winningShots.count > 1 ? .automatic : .never))
            .frame(height: 430)
        }
    }

    private func winnerCard(shot: CapturedAgentShot, index: Int, total: Int) -> some View {
        let planTitle = shot.planShotID.flatMap { snapshot.shootPlan?.shot(withID: $0)?.title }
        let styleTag = shot.recipe.styleName.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(spacing: 10) {
            // Archival matted print frame
            VStack(spacing: 8) {
                HStack {
                    Text("SELECT · 0\(index + 1)/0\(total)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color("AccentColor"))
                    if let planTitle, !planTitle.isEmpty {
                        Text("· \(planTitle)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(1)
                    }
                    Spacer()
                    if !styleTag.isEmpty && styleTag != "Original" && styleTag != "原图" {
                        Text(styleTag)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.84))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.12), in: Capsule())
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)

                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.black)

                    if let data = shot.thumbnailData, let uiImage = UIImage(data: data) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .padding(6)
                    } else {
                        VStack(spacing: 6) {
                            Image(systemName: "photo")
                                .font(.title2)
                                .foregroundStyle(.white.opacity(0.4))
                            Text("已存入系统相册")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 10)

                // Agent verdict badge
                HStack(spacing: 6) {
                    Image(systemName: shot.verdictPassed == true ? "checkmark.seal.fill" : "sparkles")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(shot.verdictPassed == true ? emerald : Color("AccentColor"))
                    Text(verdictBadgeText(for: shot))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 0.11, green: 0.11, blue: 0.115), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
            )

            // 1-Tap Darkroom Master Contact Sheet CTA
            Button {
                onOpenInDarkroom(shot)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.subheadline.weight(.bold))
                    Text("✨ 一键洗三版大片")
                        .font(.subheadline.weight(.bold))
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 46)
                .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Expandable Rejected Retakes Section

    private var rejectedShotsSection: some View {
        DisclosureGroup(isExpanded: $showRejectedShots) {
            VStack(spacing: 10) {
                ForEach(rejectedShots) { shot in
                    HStack(spacing: 12) {
                        ZStack {
                            Color.black
                            if let data = shot.thumbnailData, let img = UIImage(data: data) {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Image(systemName: "photo")
                                    .foregroundStyle(.white.opacity(0.35))
                            }
                        }
                        .frame(width: 56, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.orange.opacity(0.45), lineWidth: 0.8)
                        )

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                Text("备选")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.18), in: Capsule())
                                if let title = shot.planShotID.flatMap({ snapshot.shootPlan?.shot(withID: $0)?.title }), !title.isEmpty {
                                    Text(title)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.75))
                                        .lineLimit(1)
                                }
                            }
                            Text(shot.verdictReason ?? "状态还可以更好，已帮你重拍了更稳的。")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.84))
                                .lineLimit(2)
                        }

                        Spacer(minLength: 4)

                        Button {
                            onOpenInDarkroom(shot)
                        } label: {
                            Text("去修这张")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.85))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.12), in: Capsule())
                                .frame(minHeight: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "photo.stack")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.orange)
                Text("其他备选（\(rejectedShots.count) 张）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.86))
                Spacer()
                Text("喜欢也能挑回")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
            }
            .padding(.vertical, 4)
        }
        .tint(.white.opacity(0.75))
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var emptyCapturesView: some View {
        VStack(spacing: 10) {
            Image(systemName: "camera.aperture")
                .font(.largeTitle)
                .foregroundStyle(Color("AccentColor").opacity(0.8))
            Text("还没有拍到成片")
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
            Text("点下方「继续补拍」，让 AI 摄影师重新带你拍一组。")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.68))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Bottom Action Dock

    private var bottomActionDock: some View {
        HStack(spacing: 10) {
            Button {
                onContinueRetake(nil)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.subheadline.weight(.bold))
                    Text("继续补拍")
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 48)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                onFinishAndClose()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline.weight(.bold))
                    Text("全部存相册 · 结束")
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 48)
                .background(emerald, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(white: 0.08))
    }

    private func verdictBadgeText(for shot: CapturedAgentShot) -> String {
        if let reason = shot.verdictReason, !reason.isEmpty {
            return shot.verdictPassed == true ? "通过：\(reason)" : reason
        }
        return shot.verdictPassed == true ? "通过：神态自然，光线干净利落" : "已保存至系统相册"
    }
}
