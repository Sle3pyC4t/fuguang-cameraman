import FuguangCore
import SwiftUI
@preconcurrency import UIKit

// MARK: - Summary Sheet Quick Film Looks, Honest Critic Badges, Rejected Drawer & Fullscreen Zoom

internal struct IdentifiableZoomImage: Identifiable {
    let id = UUID()
    let image: UIImage
    let title: String
}

internal struct SummaryQuickLookOption: Identifiable, Sendable {
    let id: String
    let label: String
    let recipe: ColorRecipe

    static let curatedLooks: [SummaryQuickLookOption] = {
        func presetRecipe(lutID: String, fallbackName: String) -> ColorRecipe {
            if let builtIn = UserPresetDTO.builtInPresets.first(where: {
                $0.recipe.film.lutID?.lowercased() == lutID
            }) {
                return builtIn.recipe
            }
            return ColorRecipe(
                styleName: fallbackName,
                film: FilmAdjustments(
                    grainAmount: 0.08,
                    grainSize: 1.0,
                    halationAmount: 0.0,
                    vignetteIntensity: 0.06,
                    lutID: lutID,
                    lutIntensity: 0.90
                )
            )
        }

        return [
            SummaryQuickLookOption(id: "original", label: "原片", recipe: .identity),
            SummaryQuickLookOption(id: "kodak_portra_400", label: "柯达暖调", recipe: presetRecipe(lutID: "kodak_portra_400", fallbackName: "柯达暖调")),
            SummaryQuickLookOption(id: "fuji_classic_chrome", label: "富士经典", recipe: presetRecipe(lutID: "fuji_classic_chrome", fallbackName: "富士经典")),
            SummaryQuickLookOption(id: "ricoh_positive", label: "理光街拍", recipe: presetRecipe(lutID: "ricoh_positive", fallbackName: "理光街拍")),
            SummaryQuickLookOption(id: "leica_monochrom", label: "高级黑白", recipe: presetRecipe(lutID: "leica_monochrom", fallbackName: "高级黑白"))
        ]
    }()
}

extension AgentShootSummarySheet {

    internal func displayUIImage(for shot: CapturedAgentShot) -> UIImage? {
        if let rendered = quickLookImages[shot.shotID] {
            return rendered
        }
        if let data = shot.thumbnailData, let img = UIImage(data: data) {
            return img
        }
        return nil
    }

    @ViewBuilder
    internal func honestCriticVerdictView(for shot: CapturedAgentShot) -> some View {
        let reason = shot.verdictReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: shot.verdictPassed == true ? "checkmark.seal.fill" : (shot.verdictPassed == false ? "exclamationmark.circle.fill" : "camera.aperture"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(shot.verdictPassed == true ? opticalJade : FuguangColor.brassGold)
                Text(reason.isEmpty ? "已拍好，点照片可双指放大检查细节" : reason)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(FuguangColor.ivoryShutter.opacity(0.90))
                    .lineLimit(2)
                Spacer(minLength: 0)
            }

            if !shot.criticIssues.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(shot.criticIssues.prefix(3), id: \.self) { issue in
                            Text("建议：\(issue)")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(FuguangColor.opticalAmber)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(FuguangColor.opticalAmber.opacity(0.12), in: Capsule())
                        }
                    }
                }
            }
        }
    }

    internal func quickFilmLookStrip(for shot: CapturedAgentShot) -> some View {
        let currentLookID: String = {
            if let explicit = customLookPresetIDs[shot.shotID] {
                return explicit
            }
            let lut = shot.recipe.film.lutID?.lowercased() ?? ""
            if lut.isEmpty && shot.recipe.isIdentity { return "original" }
            if SummaryQuickLookOption.curatedLooks.contains(where: { $0.id == lut }) {
                return lut
            }
            return ""
        }()

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(SummaryQuickLookOption.curatedLooks) { option in
                    let isSelected = currentLookID == option.id
                    Button {
                        applyQuickFilmLook(option, to: shot)
                    } label: {
                        Text(option.label)
                            .font(.caption.weight(isSelected ? .semibold : .medium))
                            .tracking(0.2)
                            .foregroundStyle(isSelected ? FuguangColor.brassGold : FuguangColor.ivoryShutter.opacity(0.76))
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .fuguangGlassCapsule(
                                accent: isSelected ? FuguangColor.brassGold : nil,
                                strokeWidth: isSelected ? FuguangMetric.activeStroke : FuguangMetric.hairline
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(FuguangTactileButtonStyle())
                }
            }
            .padding(.horizontal, 10)
        }
    }

    private func applyQuickFilmLook(_ option: SummaryQuickLookOption, to shot: CapturedAgentShot) {
        FuguangHapticsEngine.shared.playFilmRollDetent()
        customLookPresetIDs[shot.shotID] = option.id
        customLookRecipes[shot.shotID] = option.recipe
        // Re-enable saving after switching film look so user can persist the new look cleanly in-place!
        savedShotIDs.remove(shot.shotID)
        keptShotIDs.insert(shot.shotID)
        saveToastMessage = nil
        renderingShotIDs.insert(shot.shotID)

        let shotID = shot.shotID
        Task { @MainActor in
            defer { renderingShotIDs.remove(shotID) }
            if let data = await onRenderQuickLook(shot, option.recipe),
               let img = UIImage(data: data) {
                quickLookImages[shotID] = img
            }
        }
    }

    // MARK: - Expandable Other Takes Section (Zero Automatic Album Pollution)

    internal var rejectedShotsSection: some View {
        DisclosureGroup(isExpanded: $showRejectedShots) {
            VStack(spacing: 10) {
                ForEach(rejectedShots) { shot in
                    let isKept = keptShotIDs.contains(shot.shotID)
                    HStack(spacing: 12) {
                        ZStack {
                            Color.black
                            if let img = displayUIImage(for: shot) {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .onTapGesture {
                                        fullscreenZoomImage = IdentifiableZoomImage(image: img, title: "其他备选")
                                    }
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
                            HStack(spacing: 5) {
                                Text("未入选")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.18), in: Capsule())
                                if let score = shot.criticScore, score > 0 {
                                    let outOfTen = score > 10 ? max(1, min(10, Int((Double(score) / 10.0).rounded()))) : score
                                    Text("\(outOfTen)/10")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.75))
                                }
                            }
                            Text(shot.verdictReason ?? "光线或状态不够理想，未默认勾选保存。")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.84))
                                .lineLimit(2)
                        }

                        Spacer(minLength: 4)

                        Button {
                            if isKept {
                                keptShotIDs.remove(shot.shotID)
                            } else {
                                keptShotIDs.insert(shot.shotID)
                            }
                        } label: {
                            Text(isKept ? "已选" : "挑回")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(isKept ? opticalJade : FuguangColor.ivoryShutter.opacity(0.86))
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .fuguangGlassCapsule(
                                    accent: isKept ? opticalJade : nil,
                                    strokeWidth: isKept ? FuguangMetric.activeStroke : FuguangMetric.hairline
                                )
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(FuguangTactileButtonStyle())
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
                Text("未入选备选（\(rejectedShots.count) 张 · 不会存入相册）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer()
            }
            .padding(.vertical, 4)
        }
        .tint(.white.opacity(0.75))
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    internal var emptyCapturesView: some View {
        VStack(spacing: 10) {
            Image(systemName: "camera.aperture")
                .font(.largeTitle)
                .foregroundStyle(Color("AccentColor").opacity(0.8))
            Text("还没有拍到成片")
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
            Text("点下方「继续补拍」，让扶光重新带你拍一组。")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.68))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - Pinch & Double-Tap Fullscreen Zoom Viewer

@MainActor
internal struct SummaryFullscreenZoomSheet: View {
    let image: UIImage
    let title: String

    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ZStack {
                    Color.black.ignoresSafeArea()
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .offset(offset)
                        .gesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    let next = min(max(lastScale * value.magnification, 1.0), 4.5)
                                    scale = next
                                    offset = clamped(offset, scale: next, in: geo.size)
                                }
                                .onEnded { _ in
                                    lastScale = scale
                                    if scale <= 1.02 {
                                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                            scale = 1.0
                                            lastScale = 1.0
                                            offset = .zero
                                            lastOffset = .zero
                                        }
                                    } else {
                                        offset = clamped(offset, scale: scale, in: geo.size)
                                        lastOffset = offset
                                    }
                                }
                        )
                        .simultaneousGesture(
                            DragGesture()
                                .onChanged { value in
                                    guard scale > 1.02 else { return }
                                    let proposed = CGSize(
                                        width: lastOffset.width + value.translation.width,
                                        height: lastOffset.height + value.translation.height
                                    )
                                    offset = clamped(proposed, scale: scale, in: geo.size)
                                }
                                .onEnded { _ in
                                    lastOffset = offset
                                },
                            including: scale > 1.02 ? .all : .subviews
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                if scale > 1.05 {
                                    scale = 1.0
                                    lastScale = 1.0
                                    offset = .zero
                                    lastOffset = .zero
                                } else {
                                    scale = 2.5
                                    lastScale = 2.5
                                }
                            }
                        }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(
                        item: Image(uiImage: image),
                        preview: SharePreview("扶光 AI 摄影师成片", image: Image(uiImage: image))
                    ) {
                        Image(systemName: "square.and.arrow.up")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func clamped(_ proposed: CGSize, scale: CGFloat, in size: CGSize) -> CGSize {
        guard scale > 1.02 else { return .zero }
        let maxX = max(0, (scale - 1.0) * size.width * 0.5)
        let maxY = max(0, (scale - 1.0) * size.height * 0.5)
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }
}
