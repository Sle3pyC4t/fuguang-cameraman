import FuguangCore
import SwiftUI
@preconcurrency import UIKit

/// V5.2 High-Craft Wrap & Curation Gallery (`成片精选`):
///
/// - Crisp `>= 960px` hero photo pager (`.page(indexDisplayMode: .never)` — ZERO UIPageControl dot overlap!)
///   with tap-to-zoom fullscreen viewer & `@GestureState` **按住看原图** (`originalUnfilteredData`).
/// - Custom page indicator + honest Vision Critic verdict + instant 1-tap **Quick Film Look Strip**
///   (`原片` / `柯达暖调` / `富士经典` / `理光街拍` / `高级黑白`) + **`洗三版大片` / `精修` / `ShareLink`**
///   cleanly positioned BELOW the photo pager so the hero photo gets `>= 320pt` unobstructed height.
/// - Honest winner-only **`保存精选到相册`** tracking exact `savedIDs` per shot (partial-failure safe,
///   post-save look edits cleanly re-save in-place without duplicating Photos entries!).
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

    internal let emerald = Color(red: 0.28, green: 0.90, blue: 0.56)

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
                let heroPhotoHeight = min(max(geo.size.height * 0.44, 310), 420)

                ZStack {
                    Color(white: 0.05).ignoresSafeArea()

                    VStack(spacing: 0) {
                        ScrollView {
                            VStack(spacing: 12) {
                                wrapSummaryHeader

                                if let toast = saveToastMessage, !toast.isEmpty {
                                    HStack(spacing: 6) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.caption.weight(.bold))
                                        Text(toast)
                                            .font(.caption.weight(.bold))
                                    }
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(emerald, in: Capsule())
                                    .transition(.move(edge: .top).combined(with: .opacity))
                                }

                                if let warning = saveWarningMessage, !warning.isEmpty {
                                    HStack(spacing: 6) {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .font(.caption.weight(.bold))
                                        Text(warning)
                                            .font(.caption.weight(.semibold))
                                    }
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(Color.orange, in: Capsule())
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
                            .padding(.top, 8)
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
                    .foregroundStyle(.white.opacity(0.9))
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

    // MARK: - Honest Wrap Header (Zero Contradictory Claims, Zero Empty 0/3 Plan Noise)

    private var wrapSummaryHeader: some View {
        let hasShots = !winningShots.isEmpty
        let savedCount = savedShotIDs.count
        let keptCount = keptShotIDs.count
        let badgeIcon = !hasShots
            ? "photo.on.rectangle"
            : (savedCount > 0 && selectedUnsavedShots.isEmpty ? "checkmark.circle.fill" : "sparkles")
        let badgeColor = !hasShots
            ? Color.white.opacity(0.68)
            : (savedCount > 0 && selectedUnsavedShots.isEmpty ? emerald : Color("AccentColor"))
        let badgeText: String = {
            guard hasShots else { return "暂未拍到成片" }
            if savedCount > 0 && selectedUnsavedShots.isEmpty {
                return "✓ 已存 \(savedCount) 张精选，未污染相册"
            }
            return "挑出 \(winningShots.count) 张精选 · 仅保存你选中的 \(keptCount) 张"
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: badgeIcon)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(badgeColor)
                Text(badgeText)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(badgeColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                Text("共拍 \(snapshot.capturedCount) 张")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.68))
            }

            if let wrap = snapshot.wrapSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !wrap.isEmpty {
                Text(wrap)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let plan = snapshot.shootPlan, plan.totalCount > 0, plan.passedCount > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "checklist")
                        .font(.caption2)
                        .foregroundStyle(emerald)
                    Text("拍摄计划：\(plan.passedCount)/\(plan.totalCount) 达标")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.78))
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
        )
    }

    // MARK: - Unobstructed Hero Photo Pager + External Controls (Zero UIPageControl Overlap!)

    private func winnersHeroStage(photoHeight: CGFloat) -> some View {
        VStack(spacing: 10) {
            // Pure unobstructed >=310pt photo pager (NO UIPageControl overlay!)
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

            // Clean custom page selector pills when > 1 winner
            if winningShots.count > 1 {
                HStack(spacing: 8) {
                    ForEach(Array(winningShots.enumerated()), id: \.element.shotID) { idx, shot in
                        let isCurrent = (selectedWinnerID ?? winningShots.first?.shotID) == shot.shotID
                        Button {
                            withAnimation(.snappy(duration: 0.22)) {
                                selectedWinnerID = shot.shotID
                            }
                        } label: {
                            Text("0\(idx + 1)")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(isCurrent ? .black : .white.opacity(0.76))
                                .padding(.horizontal, 12)
                                .frame(minHeight: 30)
                                .background(
                                    isCurrent ? Color("AccentColor") : Color.white.opacity(0.10),
                                    in: Capsule()
                                )
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Active shot's honest critic verdict, 1-tap quick film look strip & consumer actions BELOW pager!
            if let activeShot = selectedWinnerShot {
                VStack(spacing: 10) {
                    honestCriticVerdictView(for: activeShot)
                        .padding(.horizontal, 12)
                        .padding(.top, 10)

                    quickFilmLookStrip(for: activeShot)
                        .padding(.bottom, 6)
                }
                .background(Color(red: 0.11, green: 0.11, blue: 0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7)
                )

                perShotActionBar(for: activeShot)
            }
        }
    }

    private func winnerHeroPhotoCard(shot: CapturedAgentShot, index: Int, total: Int) -> some View {
        let isKept = keptShotIDs.contains(shot.shotID)
        let isSaved = savedShotIDs.contains(shot.shotID)
        let isRenderingLook = renderingShotIDs.contains(shot.shotID)
        let gradedImage = displayUIImage(for: shot)
        let originalImage = shot.originalUnfilteredData.flatMap { UIImage(data: $0) }
        let shownImage = (isComparingOriginal && originalImage != nil) ? originalImage : gradedImage

        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text("精选 \(index + 1)/\(total)")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(Color("AccentColor"))

                if let score = shot.criticScore, score > 0 {
                    let outOfTen = score > 10 ? max(1, min(10, Int((Double(score) / 10.0).rounded()))) : score
                    Text("\(outOfTen)/10")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(outOfTen >= 7 ? emerald : Color("AccentColor"), in: Capsule())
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
                            .font(.system(size: 13, weight: .bold))
                        Text(isSaved ? "已存相册" : (isKept ? "已选保存" : "不保存"))
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(isSaved ? emerald : (isKept ? Color("AccentColor") : .white.opacity(0.62)))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 32)
                    .background(Color.white.opacity(0.09), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isSaved)
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)

            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black)

                if let img = shownImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(4)
                        .onTapGesture {
                            fullscreenZoomImage = IdentifiableZoomImage(
                                image: img,
                                title: "精选 \(index + 1)/\(total)"
                            )
                        }
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.title2)
                            .foregroundStyle(.white.opacity(0.4))
                        Text("暂未生成预览")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }

                if isRenderingLook {
                    ProgressView()
                        .tint(Color("AccentColor"))
                        .padding(10)
                        .background(.black.opacity(0.70), in: Circle())
                }

                VStack {
                    HStack {
                        if isComparingOriginal {
                            Text("原图")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color("AccentColor"), in: Capsule())
                        }
                        Spacer()
                        if shownImage != nil {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white.opacity(0.88))
                                .padding(7)
                                .background(Color.black.opacity(0.68), in: Circle())
                                .allowsHitTesting(false)
                        }
                    }
                    Spacer()
                    if originalImage != nil {
                        HStack {
                            Spacer()
                            HStack(spacing: 4) {
                                Image(systemName: "rectangle.lefthalf.inset.filled.arrow.left")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("按住看原图")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(isComparingOriginal ? .black : .white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                isComparingOriginal ? Color("AccentColor") : Color.black.opacity(0.78),
                                in: Capsule()
                            )
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.7))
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
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.11, green: 0.11, blue: 0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
        )
    }

    private func perShotActionBar(for shot: CapturedAgentShot) -> some View {
        let activeRecipe = customLookRecipes[shot.shotID] ?? shot.recipe
        let gradedImage = displayUIImage(for: shot)

        return HStack(spacing: 8) {
            Button {
                onOpenInDarkroom(shot, activeRecipe, true)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.subheadline.weight(.bold))
                    Text("洗三版大片")
                        .font(.subheadline.weight(.heavy))
                        .lineLimit(1)
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 46)
                .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                onOpenInDarkroom(shot, activeRecipe, false)
            } label: {
                Text("精修")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 46)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let shareImg = gradedImage {
                ShareLink(
                    item: Image(uiImage: shareImg),
                    preview: SharePreview("扶光 AI 摄影师成片", image: Image(uiImage: shareImg))
                ) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 46)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8)
                        )
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("分享这张照片")
            }
        }
    }

    // MARK: - Bottom Action Dock (Honest Winner-Only Photos Save + Retake)

    private var bottomActionDock: some View {
        let unsaved = selectedUnsavedShots
        return HStack(spacing: 10) {
            Button {
                onContinueRetake(nil)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.subheadline.weight(.bold))
                    Text("继续补拍")
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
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
            .disabled(isSavingToPhotos)

            if !unsaved.isEmpty {
                Button {
                    Task { await saveChosenWinnersToPhotos(unsaved) }
                } label: {
                    HStack(spacing: 6) {
                        if isSavingToPhotos {
                            ProgressView()
                                .scaleEffect(0.85)
                                .tint(.black)
                        } else {
                            Image(systemName: "square.and.arrow.down.fill")
                                .font(.subheadline.weight(.bold))
                        }
                        Text("保存精选到相册 (\(unsaved.count)张)")
                            .font(.subheadline.weight(.heavy))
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
                .disabled(isSavingToPhotos)
            } else {
                Button {
                    onFinishAndClose()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline.weight(.bold))
                        Text("完成收工")
                            .font(.subheadline.weight(.heavy))
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 48)
                    .background(emerald, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(white: 0.08))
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

        // Insert ONLY the actually persisted shotIDs (never falsely mark failed shots as saved!)
        savedShotIDs.formUnion(result.savedIDs)

        let savedNow = result.savedIDs.count
        let failedCount = max(0, shots.count - savedNow)
        if savedNow > 0 {
            FuguangHapticsEngine.shared.playShutterMechanicalRelease()
        }
        withAnimation(.snappy(duration: 0.2)) {
            if failedCount == 0 && savedNow > 0 {
                saveToastMessage = "✓ 已存 \(savedNow) 张精选，未污染相册"
                saveWarningMessage = nil
            } else if savedNow > 0 {
                saveToastMessage = "✓ 已存 \(savedNow) 张精选"
                saveWarningMessage = "另有 \(failedCount) 张保存失败，可点下方重试"
            } else {
                saveToastMessage = nil
                saveWarningMessage = "保存失败，请检查相册空间后重试"
            }
        }
    }
}
