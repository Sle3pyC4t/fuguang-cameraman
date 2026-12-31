import FuguangCore
import SwiftUI
@preconcurrency import UIKit

/// V5.3 Museum-Grade Wrap & Curation Gallery (`成片精选`):
///
/// - Archival obsidian canvas (`#08080A`), borderless editorial header, concentric museum print mat
///   (`outer 20` -> `pad 8` -> `mat 12` -> `printCorner 4`), and tracked SF Mono frame indices.
/// - Single Primary CTA Hierarchy: `洗三版大片` in refined obsidian glass with `1.0pt` brass hairline;
///   bottom dock `保存精选到相册` / `完成收工` in satin Champagne Brass (`brassSheen`) — ZERO neon-green fills!
/// - Honest partial-save `savedIDs` tracking, post-save Quick Film Look re-save in-place, `@GestureState`
///   `按住看原图`, tap-to-zoom fullscreen lightbox, and native `ShareLink`.
@MainActor
public struct AgentShootSummarySheet: View {
    public let snapshot: AgentSessionSnapshot
    public let onRenderQuickLook: (CapturedAgentShot, ColorRecipe) async -> Data?
    public let onSaveSelectedShots: ([CapturedAgentShot]) async -> (savedIDs: Set<String>, permissionDenied: Bool)
    public let onOpenInDarkroom: (CapturedAgentShot, ColorRecipe?, Bool) -> Void
    public let onContinueRetake: (String?) -> Void
    public let onFinishAndClose: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State internal var showRejectedShots: Bool = false
    @State internal var selectedWinnerID: String?
    @State internal var keptShotIDs: Set<String>
    @State internal var customLookPresetIDs: [String: String] = [:]
    @State internal var customLookRecipes: [String: ColorRecipe] = [:]
    @State internal var quickLookImages: [String: UIImage] = [:]
    @State internal var renderingShotIDs: Set<String> = []
    @State internal var savedShotIDs: Set<String>
    @State internal var isSavingToPhotos: Bool = false
    @State internal var saveToastMessage: String?
    @State internal var saveWarningMessage: String?
    @State internal var showPhotosPermissionAlert: Bool = false
    @State internal var fullscreenZoomImage: IdentifiableZoomImage?
    @GestureState internal var isComparingOriginal: Bool = false

    internal let opticalJade = FuguangColor.opticalJade

    public init(
        snapshot: AgentSessionSnapshot,
        onRenderQuickLook: @escaping (CapturedAgentShot, ColorRecipe) async -> Data?,
        onSaveSelectedShots: @escaping ([CapturedAgentShot]) async -> (savedIDs: Set<String>, permissionDenied: Bool),
        onOpenInDarkroom: @escaping (CapturedAgentShot, ColorRecipe?, Bool) -> Void,
        onContinueRetake: @escaping (String?) -> Void,
        onFinishAndClose: @escaping () -> Void
    ) {
        self.snapshot = snapshot
        self.onRenderQuickLook = onRenderQuickLook
        self.onSaveSelectedShots = onSaveSelectedShots
        self.onOpenInDarkroom = onOpenInDarkroom
        self.onContinueRetake = onContinueRetake
        self.onFinishAndClose = onFinishAndClose

        let winners = Self.computeWinningShots(from: snapshot)
        _selectedWinnerID = State(initialValue: winners.first?.shotID ?? snapshot.capturedShots.first?.shotID)
        _keptShotIDs = State(initialValue: Set(winners.map(\.shotID)))
        _savedShotIDs = State(initialValue: Set(snapshot.capturedShots.compactMap { shot in
            (shot.phAssetLocalID?.isEmpty == false) ? shot.shotID : nil
        }))
    }

    internal static func computeWinningShots(from snapshot: AgentSessionSnapshot) -> [CapturedAgentShot] {
        let curated = snapshot.topShots
        if !curated.isEmpty { return curated }
        let nonRejected = snapshot.capturedShots.filter { $0.verdictPassed != false }
        return nonRejected.isEmpty ? snapshot.capturedShots : nonRejected
    }

    internal var winningShots: [CapturedAgentShot] {
        Self.computeWinningShots(from: snapshot)
    }

    internal var selectedWinnerShot: CapturedAgentShot? {
        if let id = selectedWinnerID, let matched = winningShots.first(where: { $0.shotID == id }) {
            return matched
        }
        return winningShots.first
    }

    internal var rejectedShots: [CapturedAgentShot] {
        snapshot.rejectedShots
    }

    internal var selectedUnsavedShots: [CapturedAgentShot] {
        snapshot.capturedShots
            .filter { keptShotIDs.contains($0.shotID) && !savedShotIDs.contains($0.shotID) }
            .map { shot in
                var copy = shot
                if let custom = customLookRecipes[shot.shotID] {
                    copy.recipe = custom
                }
                return copy
            }
    }

    public var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let heroPhotoHeight = min(max(geo.size.height * 0.46, 320), 436)

                ZStack {
                    FuguangColor.obsidianCanvas.ignoresSafeArea()

                    VStack(spacing: 0) {
                        ScrollView {
                            VStack(spacing: 12) {
                                editorialHeaderStrip

                                if let toast = saveToastMessage, !toast.isEmpty {
                                    HStack(spacing: 6) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(opticalJade)
                                        Text(toast)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(FuguangColor.ivoryShutter)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .fuguangGlassCapsule(accent: opticalJade, strokeWidth: FuguangMetric.hairline)
                                    .transition(.move(edge: .top).combined(with: .opacity))
                                }

                                if let warning = saveWarningMessage, !warning.isEmpty {
                                    HStack(spacing: 6) {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(FuguangColor.opticalAmber)
                                        Text(warning)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(FuguangColor.ivoryShutter)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .fuguangGlassCapsule(accent: FuguangColor.opticalAmber, strokeWidth: FuguangMetric.hairline)
                                    .transition(.move(edge: .top).combined(with: .opacity))
                                }

                                if winningShots.isEmpty {
                                    emptyCapturesView
                                } else {
                                    winnersHeroStage(photoHeight: heroPhotoHeight)
                                }

                                if !rejectedShots.isEmpty {
                                    rejectedShotsSection
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 6)
                            .padding(.bottom, 18)
                        }

                        bottomActionDock
                    }
                }
            }
            .navigationTitle("成片精选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        dismiss()
                    }
                    .foregroundStyle(FuguangColor.ivoryShutter.opacity(0.88))
                }
            }
            .alert("需要相册保存权限", isPresented: $showPhotosPermissionAlert) {
                Button("去系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("请在系统「设置 → 扶光 → 照片」中允许添加照片，再点保存精选。")
            }
            .fullScreenCover(item: $fullscreenZoomImage) { item in
                SummaryFullscreenZoomSheet(image: item.image, title: item.title)
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Borderless Editorial Header Strip (Reclaims Vertical Space for the Photograph)

    private var editorialHeaderStrip: some View {
        let hasShots = !winningShots.isEmpty
        let savedCount = savedShotIDs.count
        let keptCount = keptShotIDs.count
        let statusAccent = !hasShots
            ? Color.white.opacity(0.55)
            : (savedCount > 0 && selectedUnsavedShots.isEmpty ? opticalJade : FuguangColor.brassGold)
        let statusText: String = {
            guard hasShots else { return "暂未拍到成片" }
            if savedCount > 0 && selectedUnsavedShots.isEmpty {
                return "已存 \(savedCount) 张精选，未污染相册"
            }
            return "精选 \(winningShots.count) 张 · 仅保存你选中的 \(keptCount) 张"
        }()

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusAccent)
                    .frame(width: 5, height: 5)
                Text(statusText)
                    .font(FuguangFont.microLabel)
                    .tracking(0.3)
                    .foregroundStyle(statusAccent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                Text("TOTAL \(String(format: "%02d", snapshot.capturedCount))")
                    .font(FuguangFont.opticalReadout(size: 10.5, weight: .medium))
                    .tracking(0.6)
                    .foregroundStyle(.white.opacity(0.50))
            }

            if let wrap = snapshot.wrapSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !wrap.isEmpty {
                Text(wrap)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(FuguangColor.ivoryShutter.opacity(0.84))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let plan = snapshot.shootPlan, plan.totalCount > 0, plan.passedCount > 0 {
                Text("拍摄计划 \(plan.passedCount)/\(plan.totalCount) 达标")
                    .font(FuguangFont.opticalReadout(size: 10.5, weight: .medium))
                    .foregroundStyle(opticalJade.opacity(0.86))
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }

    // MARK: - Unobstructed Museum Hero Photo Pager + External Controls (Zero UIPageControl Overlap!)

    private func winnersHeroStage(photoHeight: CGFloat) -> some View {
        VStack(spacing: 10) {
            TabView(selection: Binding(
                get: { selectedWinnerID ?? winningShots.first?.shotID ?? "" },
                set: { selectedWinnerID = $0 }
            )) {
                ForEach(Array(winningShots.enumerated()), id: \.element.shotID) { idx, shot in
                    winnerHeroPhotoCard(shot: shot, index: idx, total: winningShots.count)
                        .tag(shot.shotID)
                        .padding(.horizontal, 1)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: photoHeight)

            // Hairline obsidian-brass page index selector (NO solid yellow fill!)
            if winningShots.count > 1 {
                HStack(spacing: 8) {
                    ForEach(Array(winningShots.enumerated()), id: \.element.shotID) { idx, shot in
                        let isCurrent = (selectedWinnerID ?? winningShots.first?.shotID) == shot.shotID
                        Button {
                            withAnimation(FuguangMotion.opticalSnap) {
                                selectedWinnerID = shot.shotID
                            }
                        } label: {
                            Text(String(format: "%02d", idx + 1))
                                .font(FuguangFont.opticalReadout(size: 11, weight: isCurrent ? .bold : .medium))
                                .tracking(0.6)
                                .foregroundStyle(isCurrent ? FuguangColor.brassGold : Color.white.opacity(0.58))
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .fuguangGlassCapsule(
                                    accent: isCurrent ? FuguangColor.brassGold : nil,
                                    strokeWidth: isCurrent ? FuguangMetric.activeStroke : FuguangMetric.hairline
                                )
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(FuguangTactileButtonStyle())
                    }
                }
            }

            if let activeShot = selectedWinnerShot {
                VStack(spacing: 8) {
                    honestCriticVerdictView(for: activeShot)
                        .padding(.horizontal, 12)
                        .padding(.top, 10)

                    quickFilmLookStrip(for: activeShot)
                        .padding(.bottom, 4)
                }
                .background(FuguangColor.obsidianSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(FuguangColor.specularHairline, lineWidth: FuguangMetric.hairline)
                )

                perShotActionBar(for: activeShot)
            }
        }
    }

    /// Museum archival mat (`outer 20` -> `pad 8` -> `mat 12` -> `printCorner 4`).
    private func winnerHeroPhotoCard(shot: CapturedAgentShot, index: Int, total: Int) -> some View {
        let isKept = keptShotIDs.contains(shot.shotID)
        let isSaved = savedShotIDs.contains(shot.shotID)
        let isRenderingLook = renderingShotIDs.contains(shot.shotID)
        let gradedImage = displayUIImage(for: shot)
        let originalImage = shot.originalUnfilteredData.flatMap { UIImage(data: $0) }
        let shownImage = (isComparingOriginal && originalImage != nil) ? originalImage : gradedImage

        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text(String(format: "%02d / %02d", index + 1, total))
                    .font(FuguangFont.opticalReadout(size: 11, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(FuguangColor.brassGold)

                if let score = shot.criticScore, score > 0 {
                    let outOfTen = score > 10 ? max(1, min(10, Int((Double(score) / 10.0).rounded()))) : score
                    let stampAccent = outOfTen >= 7 ? opticalJade : FuguangColor.brassGold
                    Text("\(outOfTen)/10")
                        .font(FuguangFont.opticalReadout(size: 10.5, weight: .semibold))
                        .foregroundStyle(stampAccent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(stampAccent.opacity(0.12), in: Capsule())
                        .overlay(Capsule().strokeBorder(stampAccent.opacity(0.50), lineWidth: FuguangMetric.hairline))
                }

                Spacer(minLength: 4)

                Button {
                    FuguangHapticsEngine.shared.playFilmRollDetent()
                    if isKept {
                        keptShotIDs.remove(shot.shotID)
                    } else {
                        keptShotIDs.insert(shot.shotID)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isSaved ? "checkmark.circle.fill" : (isKept ? "checkmark.circle.fill" : "circle"))
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(isSaved ? "已存相册" : (isKept ? "已选保存" : "不保存"))
                            .font(FuguangFont.microLabel)
                    }
                    .foregroundStyle(isSaved ? opticalJade : (isKept ? FuguangColor.brassGold : Color.white.opacity(0.56)))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Color.white.opacity(0.06), in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(
                            (isSaved ? opticalJade : (isKept ? FuguangColor.brassGold : Color.white)).opacity(0.28),
                            lineWidth: FuguangMetric.hairline
                        )
                    )
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FuguangTactileButtonStyle())
                .disabled(isSaved)
            }
            .padding(.horizontal, 6)

            // Concentric archival print mat (`cardInner = 12`, photo `printCorner = 4`)
            ZStack {
                RoundedRectangle(cornerRadius: FuguangMetric.cardInner, style: .continuous)
                    .fill(Color.black)

                if let img = shownImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: FuguangMetric.printCorner, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: FuguangMetric.printCorner, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.08), lineWidth: FuguangMetric.hairline)
                        )
                        .padding(6)
                        .onTapGesture {
                            fullscreenZoomImage = IdentifiableZoomImage(
                                image: img,
                                title: String(format: "%02d / %02d", index + 1, total)
                            )
                        }
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.title2)
                            .foregroundStyle(.white.opacity(0.35))
                        Text("暂未生成预览")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.50))
                    }
                }

                if isRenderingLook {
                    ProgressView()
                        .tint(FuguangColor.brassGold)
                        .padding(10)
                        .fuguangGlassCircle(size: 40)
                }

                VStack {
                    HStack {
                        if isComparingOriginal {
                            Text("原图")
                                .font(FuguangFont.microLabel)
                                .foregroundStyle(FuguangColor.brassGold)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .fuguangGlassCapsule(accent: FuguangColor.brassGold, strokeWidth: FuguangMetric.activeStroke)
                        }
                        Spacer()
                        if shownImage != nil {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(FuguangColor.ivoryShutter.opacity(0.85))
                                .fuguangGlassCircle(size: 28)
                                .allowsHitTesting(false)
                        }
                    }
                    Spacer()
                    if originalImage != nil {
                        HStack {
                            Spacer()
                            HStack(spacing: 4) {
                                Image(systemName: "rectangle.lefthalf.inset.filled.arrow.left")
                                    .font(.system(size: 11, weight: .medium))
                                Text("按住看原图")
                                    .font(FuguangFont.microLabel)
                            }
                            .foregroundStyle(isComparingOriginal ? FuguangColor.brassGold : FuguangColor.ivoryShutter)
                            .padding(.horizontal, 11)
                            .frame(height: 32)
                            .fuguangGlassCapsule(
                                accent: isComparingOriginal ? FuguangColor.brassGold : nil,
                                strokeWidth: isComparingOriginal ? FuguangMetric.activeStroke : FuguangMetric.hairline
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .updating($isComparingOriginal) { _, state, _ in
                                        state = true
                                    }
                            )
                        }
                    }
                }
                .padding(8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FuguangColor.obsidianSurface, in: RoundedRectangle(cornerRadius: FuguangMetric.cardOuter, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FuguangMetric.cardOuter, style: .continuous)
                .strokeBorder(FuguangColor.specularHairline, lineWidth: FuguangMetric.hairline)
        )
    }

    /// Refined Secondary Actions Row (`洗三版大片` in obsidian glass + 1pt brass hairline, `精修`, `ShareLink`).
    private func perShotActionBar(for shot: CapturedAgentShot) -> some View {
        let activeRecipe = customLookRecipes[shot.shotID] ?? shot.recipe
        let gradedImage = displayUIImage(for: shot)

        return HStack(spacing: 8) {
            Button {
                onOpenInDarkroom(shot, activeRecipe, true)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FuguangColor.brassGold)
                    Text("洗三版大片")
                        .font(.subheadline.weight(.semibold))
                        .tracking(0.3)
                        .foregroundStyle(FuguangColor.ivoryShutter)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 46)
                .fuguangGlassCard(cornerRadius: 14, accent: FuguangColor.brassGold, strokeWidth: FuguangMetric.activeStroke)
                .contentShape(Rectangle())
            }
            .buttonStyle(FuguangTactileButtonStyle())

            Button {
                onOpenInDarkroom(shot, activeRecipe, false)
            } label: {
                Text("精修")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(FuguangColor.ivoryShutter)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 46)
                    .fuguangGlassCard(cornerRadius: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(FuguangTactileButtonStyle())

            if let shareImg = gradedImage {
                ShareLink(
                    item: Image(uiImage: shareImg),
                    preview: SharePreview("扶光 AI 摄影师成片", image: Image(uiImage: shareImg))
                ) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(FuguangColor.ivoryShutter)
                        .frame(width: 48, height: 46)
                        .fuguangGlassCard(cornerRadius: 14)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("分享这张照片")
            }
        }
    }

    // MARK: - Bottom Action Dock (Single Luxury Satin-Brass Primary CTA!)

    private var bottomActionDock: some View {
        let unsaved = selectedUnsavedShots
        return HStack(spacing: 10) {
            Button {
                onContinueRetake(nil)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.subheadline.weight(.semibold))
                    Text("继续补拍")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(FuguangColor.ivoryShutter)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 48)
                .fuguangGlassCard(cornerRadius: 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(FuguangTactileButtonStyle())
            .disabled(isSavingToPhotos)

            if !unsaved.isEmpty {
                Button {
                    Task { await saveChosenWinnersToPhotos(unsaved) }
                } label: {
                    HStack(spacing: 6) {
                        if isSavingToPhotos {
                            ProgressView()
                                .scaleEffect(0.85)
                                .tint(FuguangColor.obsidianCanvas)
                        } else {
                            Image(systemName: "square.and.arrow.down.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                        Text("保存精选到相册 (\(unsaved.count)张)")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(FuguangColor.obsidianCanvas)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 48)
                    .background(FuguangColor.brassSheen, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.45), Color.clear],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: FuguangMetric.hairline
                            )
                    )
                    .shadow(color: FuguangColor.brassGold.opacity(0.22), radius: 10, y: 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FuguangTactileButtonStyle())
                .disabled(isSavingToPhotos)
            } else {
                Button {
                    onFinishAndClose()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                        Text("完成收工")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(FuguangColor.obsidianCanvas)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 48)
                    .background(FuguangColor.brassSheen, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.45), Color.clear],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: FuguangMetric.hairline
                            )
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(FuguangTactileButtonStyle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(FuguangColor.obsidianSurface)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: FuguangMetric.hairline)
        }
    }

    internal func saveChosenWinnersToPhotos(_ shots: [CapturedAgentShot]) async {
        guard !shots.isEmpty else { return }
        isSavingToPhotos = true
        saveWarningMessage = nil
        defer { isSavingToPhotos = false }

        let result = await onSaveSelectedShots(shots)
        if result.permissionDenied {
            showPhotosPermissionAlert = true
            return
        }

        savedShotIDs.formUnion(result.savedIDs)

        let savedNow = result.savedIDs.count
        let failedCount = max(0, shots.count - savedNow)
        if savedNow > 0 {
            FuguangHapticsEngine.shared.playShutterMechanicalRelease()
        }
        withAnimation(FuguangMotion.opticalSnap) {
            if failedCount == 0 && savedNow > 0 {
                saveToastMessage = "已存 \(savedNow) 张精选，未污染相册"
                saveWarningMessage = nil
            } else if savedNow > 0 {
                saveToastMessage = "已存 \(savedNow) 张精选"
                saveWarningMessage = "另有 \(failedCount) 张保存失败，可点下方重试"
            } else {
                saveToastMessage = nil
                saveWarningMessage = "保存失败，请检查相册空间后重试"
            }
        }
    }
}
