@preconcurrency import CoreImage
import ImageIO
import FuguangCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

extension DarkroomScreen {

    // MARK: - Preview Canvas (Clamped Pinch/Pan + Canvas Undo/Redo + @GestureState Compare)

    internal var previewCanvas: some View {
        GeometryReader { canvasGeo in
            ZStack {
                Color.black

                let displayImage = isComparingOriginal ? viewModel.originalPreviewImage : (viewModel.gradedPreviewImage ?? viewModel.originalPreviewImage)
                if let displayImage {
                    Image(uiImage: displayImage)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(zoomScale)
                        .offset(panOffset)
                        .gesture(magnificationGesture(canvasSize: canvasGeo.size))
                        .simultaneousGesture(
                            panGesture(canvasSize: canvasGeo.size),
                            including: zoomScale > 1.02 ? .all : .subviews
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                if zoomScale > 1.05 {
                                    zoomScale = 1.0
                                    lastZoomScale = 1.0
                                    panOffset = .zero
                                    lastPanOffset = .zero
                                } else {
                                    zoomScale = 2.4
                                    lastZoomScale = 2.4
                                }
                            }
                        }
                } else {
                    ProgressView("加载照片中…")
                        .tint(.white)
                }

                // Canvas overlays
                VStack {
                    HStack(spacing: 8) {
                        if isComparingOriginal {
                            Text("原图")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(Color("AccentColor"), in: Capsule())
                        } else if !viewModel.recipeHistory.isEmpty || !viewModel.redoHistory.isEmpty {
                            HStack(spacing: 2) {
                                Button {
                                    undoRecipe()
                                } label: {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(viewModel.recipeHistory.isEmpty ? .white.opacity(0.32) : .white)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(viewModel.recipeHistory.isEmpty)
                                .accessibilityLabel("撤销")

                                Rectangle()
                                    .fill(.white.opacity(0.18))
                                    .frame(width: 0.8, height: 16)

                                Button {
                                    redoRecipe()
                                } label: {
                                    Image(systemName: "arrow.uturn.forward")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(viewModel.redoHistory.isEmpty ? .white.opacity(0.32) : .white)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(viewModel.redoHistory.isEmpty)
                                .accessibilityLabel("重做")
                            }
                            .background(.black.opacity(0.62), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.7))
                        }

                        Spacer()

                        if viewModel.isRenderingPreview || viewModel.isGeneratingAI || viewModel.isGeneratingContactSheet {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .scaleEffect(0.75)
                                    .tint(Color("AccentColor"))
                                Text(viewModel.isGeneratingContactSheet ? "正在洗出三张大师样片…" : (viewModel.isGeneratingAI ? "AI 修图中…" : "更新中…"))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.72), in: Capsule())
                        }
                    }
                    .padding(10)

                    Spacer()

                    if showVoiceOverlay {
                        VoiceCommandBar(
                            recognizer: speechRecognizer,
                            placeholder: "说出修图想法，比如：亮一点、更有氛围感",
                            isPushToTalk: false,
                            onCancel: {
                                showVoiceOverlay = false
                            },
                            onSubmit: { spoken in
                                showVoiceOverlay = false
                                Task { await submitNaturalLanguageInstruction(spoken) }
                            }
                        )
                        .frame(maxWidth: 420)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if showMissingKeyPrompt && !settings.hasConfiguredAIKey {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color("AccentColor"))
                            Text("配置 AI 密钥后可使用自然语言修图")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Button("去设置") {
                                showMissingKeyPrompt = false
                                showSettingsSheet = true
                            }
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color("AccentColor"), in: Capsule())
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.black.opacity(0.82), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.55), lineWidth: 0.8))
                        .padding(.bottom, 8)
                    }

                    if let toastMessage = viewModel.statusToast {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(FuguangColor.opticalJade)
                            Text(toastMessage)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(FuguangColor.ivoryShutter)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .fuguangGlassCapsule(accent: FuguangColor.opticalJade, strokeWidth: FuguangMetric.hairline)
                        .padding(.bottom, 8)
                    }

                    if let bannerMessage = viewModel.errorBanner {
                        HStack(spacing: 6) {
                            Text(bannerMessage)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                            Button {
                                self.viewModel.errorBanner = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("关闭错误提示")
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 4)
                        .padding(.vertical, 4)
                        .background(Color.red.opacity(0.86), in: Capsule())
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                    }

                    // Bottom-right dedicated @GestureState hold-to-compare button (44×44pt HIG target, unfreezable!)
                    if !showVoiceOverlay && !viewModel.activeRecipe.isIdentity {
                        HStack {
                            Spacer()
                            HStack(spacing: 5) {
                                Image(systemName: "rectangle.lefthalf.inset.filled.arrow.left")
                                    .font(.caption2.weight(.medium))
                                Text("按住对比")
                                    .font(FuguangFont.microLabel)
                            }
                            .foregroundStyle(isComparingOriginal ? FuguangColor.brassGold : FuguangColor.ivoryShutter)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .fuguangGlassCapsule(
                                accent: isComparingOriginal ? FuguangColor.brassGold : nil,
                                strokeWidth: isComparingOriginal ? FuguangMetric.activeStroke : FuguangMetric.hairline
                            )
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .updating($isComparingOriginal) { _, state, _ in
                                        state = true
                                    }
                            )
                            .padding(.trailing, 10)
                            .padding(.bottom, 4)
                        }
                    }
                }
            }
        }
        .clipped()
    }

    internal func clampPanOffset(_ proposed: CGSize, scale: CGFloat, canvasSize: CGSize) -> CGSize {
        guard scale > 1.02 else { return .zero }
        let maxX = max(0, (scale - 1.0) * canvasSize.width * 0.5)
        let maxY = max(0, (scale - 1.0) * canvasSize.height * 0.5)
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    internal func magnificationGesture(canvasSize: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let next = min(max(lastZoomScale * value.magnification, 1.0), 5.0)
                zoomScale = next
                panOffset = clampPanOffset(panOffset, scale: next, canvasSize: canvasSize)
            }
            .onEnded { _ in
                lastZoomScale = zoomScale
                if zoomScale <= 1.02 {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        zoomScale = 1.0
                        lastZoomScale = 1.0
                        panOffset = .zero
                        lastPanOffset = .zero
                    }
                } else {
                    let clamped = clampPanOffset(panOffset, scale: zoomScale, canvasSize: canvasSize)
                    panOffset = clamped
                    lastPanOffset = clamped
                }
            }
    }

    internal func panGesture(canvasSize: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                guard zoomScale > 1.02 else { return }
                let proposed = CGSize(
                    width: lastPanOffset.width + value.translation.width,
                    height: lastPanOffset.height + value.translation.height
                )
                panOffset = clampPanOffset(proposed, scale: zoomScale, canvasSize: canvasSize)
            }
            .onEnded { _ in
                lastPanOffset = panOffset
            }
    }

}
