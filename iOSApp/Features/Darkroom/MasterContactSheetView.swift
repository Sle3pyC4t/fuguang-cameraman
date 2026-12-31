import FuguangCore
import SwiftUI
@preconcurrency import UIKit

/// V3.0 Flagship Silver-Halide Master Lightbox (`一拍三境 · 大师印相灯箱`):
///
/// Displays 3 radically distinct AI-curated master print interpretations side-by-side in a
/// tactile museum-matted horizontal pager, each rendered directly from Darkroom's already-materialized
/// `1800px` working image + `SemanticMasks` via `GradingEngine.renderPreview` (zero 48MP re-demosaic!).
@MainActor
public struct MasterContactSheetView: View {
    public let variants: [MasterPrintVariant]
    public let curatorNote: String
    public let renderedImages: [String: UIImage]
    public let originalPreviewImage: UIImage?
    public let isRendering: Bool
    public let isExporting: Bool
    public let feedbackToast: String?
    public let errorMessage: String?
    public let onDismissError: (() -> Void)?
    public let onSelectVariant: (MasterPrintVariant) -> Void
    public let onExportVariant: (MasterPrintVariant) -> Void
    public let onRegenerate: (() -> Void)?
    public let onDismiss: () -> Void

    @State private var selectedVariantID: String?
    @GestureState private var isComparingOriginal: Bool = false

    public init(
        variants: [MasterPrintVariant],
        curatorNote: String,
        renderedImages: [String: UIImage],
        originalPreviewImage: UIImage? = nil,
        isRendering: Bool = false,
        isExporting: Bool = false,
        feedbackToast: String? = nil,
        errorMessage: String? = nil,
        onDismissError: (() -> Void)? = nil,
        onSelectVariant: @escaping (MasterPrintVariant) -> Void,
        onExportVariant: @escaping (MasterPrintVariant) -> Void,
        onRegenerate: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.variants = variants
        self.curatorNote = curatorNote
        self.renderedImages = renderedImages
        self.originalPreviewImage = originalPreviewImage
        self.isRendering = isRendering
        self.isExporting = isExporting
        self.feedbackToast = feedbackToast
        self.errorMessage = errorMessage
        self.onDismissError = onDismissError
        self.onSelectVariant = onSelectVariant
        self.onExportVariant = onExportVariant
        self.onRegenerate = onRegenerate
        self.onDismiss = onDismiss
        _selectedVariantID = State(initialValue: variants.first?.id)
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                // Darkroom archival obsidian backdrop
                FuguangColor.obsidianCanvas.ignoresSafeArea()

                VStack(spacing: 12) {
                    if !curatorNote.isEmpty {
                        HStack(spacing: 7) {
                            Image(systemName: "sparkles")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(FuguangColor.brassGold)
                            Text(curatorNote)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(FuguangColor.ivoryShutter.opacity(0.84))
                                .lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(FuguangColor.obsidianSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(FuguangColor.specularHairline, lineWidth: FuguangMetric.hairline)
                        )
                        .padding(.horizontal, 16)
                    }

                    if let feedbackToast, !feedbackToast.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(FuguangColor.opticalJade)
                            Text(feedbackToast)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(FuguangColor.ivoryShutter)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .fuguangGlassCapsule(accent: FuguangColor.opticalJade, strokeWidth: FuguangMetric.hairline)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if let errorMessage, !errorMessage.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .foregroundStyle(.white)
                            Text(errorMessage)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                            Spacer(minLength: 0)
                            if let onDismissError {
                                Button(action: onDismissError) {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.88))
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("关闭错误提示")
                            }
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 4)
                        .padding(.vertical, 5)
                        .background(Color.red.opacity(0.88), in: Capsule())
                        .padding(.horizontal, 16)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if variants.isEmpty || (isRendering && renderedImages.isEmpty) {
                        Spacer()
                        VStack(spacing: 12) {
                            ProgressView()
                                .tint(Color("AccentColor"))
                                .scaleEffect(1.15)
                            Text("正在暗房洗出三张大师样片…")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.86))
                        }
                        Spacer()
                    } else {
                        TabView(selection: Binding(
                            get: { selectedVariantID ?? variants.first?.id ?? "" },
                            set: { selectedVariantID = $0 }
                        )) {
                            ForEach(Array(variants.enumerated()), id: \.element.id) { index, variant in
                                masterPrintCard(variant: variant, index: index, total: variants.count)
                                    .tag(variant.id)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 4)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))

                        // Tactile hairline obsidian-brass film-frame index strip
                        HStack(spacing: 10) {
                            ForEach(Array(variants.enumerated()), id: \.element.id) { idx, variant in
                                let isCurrent = (selectedVariantID ?? variants.first?.id) == variant.id
                                Button {
                                    withAnimation(FuguangMotion.opticalSnap) {
                                        selectedVariantID = variant.id
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(String(format: "%02d", idx + 1))
                                            .font(FuguangFont.opticalReadout(size: 10.5, weight: isCurrent ? .bold : .medium))
                                        Text(variant.aspectBadge)
                                            .font(FuguangFont.opticalReadout(size: 10.5, weight: .medium))
                                    }
                                    .tracking(0.5)
                                    .foregroundStyle(isCurrent ? FuguangColor.brassGold : Color.white.opacity(0.62))
                                    .padding(.horizontal, 12)
                                    .frame(height: 32)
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
                        .padding(.bottom, 10)
                    }
                }
                .padding(.top, 6)
            }
            .navigationTitle("一拍三境 · 大师印相")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("返回") {
                        onDismiss()
                    }
                    .foregroundStyle(.white.opacity(0.9))
                }

                if let onRegenerate {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            onRegenerate()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption.weight(.semibold))
                                Text("重洗")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(Color("AccentColor"))
                        }
                        .disabled(isRendering || isExporting)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: variants) { _, updated in
            if let current = selectedVariantID, updated.contains(where: { $0.id == current }) {
                return
            }
            selectedVariantID = updated.first?.id
        }
    }

    // MARK: - Silver-Halide Museum Matted Print Card

    private func masterPrintCard(variant: MasterPrintVariant, index: Int, total: Int) -> some View {
        VStack(spacing: 12) {
            // Concentric archival print container (`outer 20` -> `pad 8` -> `mat 12` -> `print 3pt`)
            VStack(spacing: 8) {
                HStack {
                    Text(String(format: "FUGUANG · MASTER PRINT · %02d/%02d", index + 1, total))
                        .font(FuguangFont.opticalReadout(size: 9.5, weight: .semibold))
                        .tracking(1.2)
                        .foregroundStyle(FuguangColor.brassGold.opacity(0.88))
                        .lineLimit(1)
                    Spacer()
                    Text(variant.aspectBadge)
                        .font(FuguangFont.opticalReadout(size: 10, weight: .semibold))
                        .tracking(0.4)
                        .foregroundStyle(FuguangColor.ivoryShutter.opacity(0.84))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .overlay(Capsule().strokeBorder(FuguangColor.specularHairline, lineWidth: FuguangMetric.hairline))
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)

                // Concentric matted print canvas with @GestureState Hold-to-Compare original
                ZStack {
                    RoundedRectangle(cornerRadius: FuguangMetric.cardInner, style: .continuous)
                        .fill(Color.black)

                    let shownImage: UIImage? = (isComparingOriginal && originalPreviewImage != nil)
                        ? originalPreviewImage
                        : renderedImages[variant.id]

                    if let image = shownImage {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: FuguangMetric.hairline)
                            )
                            .padding(8)
                            .shadow(color: .black.opacity(0.65), radius: 10, y: 4)
                    } else {
                        VStack(spacing: 8) {
                            ProgressView()
                                .tint(FuguangColor.brassGold)
                            Text("暗房显影中…")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.65))
                        }
                    }

                    if originalPreviewImage != nil && renderedImages[variant.id] != nil {
                        VStack {
                            HStack {
                                if isComparingOriginal {
                                    Text("原图")
                                        .font(FuguangFont.microLabel)
                                        .foregroundStyle(FuguangColor.brassGold)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .fuguangGlassCapsule(accent: FuguangColor.brassGold, strokeWidth: FuguangMetric.activeStroke)
                                }
                                Spacer()
                            }
                            Spacer()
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
                        .padding(8)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Poetic title & subtitle
                VStack(alignment: .leading, spacing: 3) {
                    Text(variant.title)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(FuguangColor.ivoryShutter)
                        .lineLimit(1)
                    if !variant.subtitle.isEmpty {
                        Text(variant.subtitle)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(FuguangColor.obsidianSurface, in: RoundedRectangle(cornerRadius: FuguangMetric.cardOuter, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: FuguangMetric.cardOuter, style: .continuous)
                    .strokeBorder(FuguangColor.specularHairline, lineWidth: FuguangMetric.hairline)
            )

            // Action row: Satin-Brass `选用此境` + Obsidian Glass `保存` + `ShareLink`
            HStack(spacing: 8) {
                Button {
                    onSelectVariant(variant)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                        Text("选用此境")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(FuguangColor.obsidianCanvas)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 46)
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
                .disabled(isExporting)

                Button {
                    onExportVariant(variant)
                } label: {
                    HStack(spacing: 5) {
                        if isExporting {
                            ProgressView()
                                .scaleEffect(0.8)
                                .tint(FuguangColor.ivoryShutter)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                                .font(.subheadline.weight(.medium))
                        }
                        Text("保存")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(FuguangColor.ivoryShutter)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 46)
                    .fuguangGlassCard(cornerRadius: 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FuguangTactileButtonStyle())
                .disabled(isExporting)

                if let rendered = renderedImages[variant.id] {
                    ShareLink(
                        item: Image(uiImage: rendered),
                        preview: SharePreview("扶光 · \(variant.title)", image: Image(uiImage: rendered))
                    ) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(FuguangColor.ivoryShutter)
                            .frame(width: 48, height: 46)
                            .fuguangGlassCard(cornerRadius: 14)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("分享这张大片")
                }
            }
        }
    }
}
