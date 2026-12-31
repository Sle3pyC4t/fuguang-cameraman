@preconcurrency import AVFoundation
@preconcurrency import AVKit
import ImageIO
import FuguangCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

extension ViewfinderScreen {

    // MARK: - Bottom Control Deck (Lean One-Handed Ergonomics + Gravity-Rotated Icons)

    internal var bottomControlDeck: some View {
        VStack(spacing: 8) {
            // Zoom Row: ZStack-centered above Shutter, `◎ 主角` (44pt) on left & Flip (44pt) on right — zero overlap even at 5 zoom stops on 393pt!
            ZStack {
                zoomWheel

                HStack(spacing: 0) {
                    subjectLassoButton
                    Spacer(minLength: 0)
                    flipCameraButton
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)

            if settings.isProMode && showProApertureStrip {
                proApertureStripContent
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if showFilterIntensitySlider && !cameraEngine.activeRecipe.isIdentity {
                filterIntensitySliderBar
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            visualFilterStrip

            // Primary Action Row: Gallery | Isolated ~0Hz AlignedShutterButton | Gravity-Rotated "帮我拍"
            HStack {
                galleryAndDarkroomButton
                Spacer()
                AlignedShutterButton(
                    alignmentBadge: motionTracker.alignmentBadgeModel,
                    isCapturingPhoto: cameraEngine.isCapturingPhoto,
                    isCapturingBurst: cameraEngine.isCapturingBurst,
                    isCountingDown: viewModel.countdownRemaining != nil,
                    isDisabled: cameraEngine.authorizationStatus == .denied || cameraEngine.authorizationStatus == .restricted,
                    enableHaptics: settings.enableHaptics,
                    onSingleCapture: {
                        triggerSingleCapture()
                    },
                    onBurstCapture: {
                        triggerBurstCapture()
                    }
                )
                Spacer()
                VoiceDirectorButton(
                    isAnalyzing: viewModel.isAnalyzingDirector,
                    isListening: speechRecognizer.isListening,
                    audioLevel: speechRecognizer.audioLevel,
                    onSingleTapDirector: {
                        Task { await triggerDirectorAnalysis(userIntent: nil) }
                    },
                    onHoldStartListening: {
                        startVoiceCommandCapture()
                    },
                    onHoldEndListening: {
                        endVoiceCommandCapture()
                    },
                    onHoldCancelListening: {
                        cancelVoiceCommandCapture()
                    }
                )
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .disabled(cameraEngine.authorizationStatus == .denied || cameraEngine.authorizationStatus == .restricted)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 6)
        }
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.42), Color.black.opacity(0.84)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    /// Apple-Camera-style compact bottom mode switcher (`自由拍 | AI 摄影师`, 28pt tall, zero top-bar overflow!).
    internal var visualFilterStrip: some View {
        let pinned = persistenceStore.pinnedPresets
        let neutralPreset = pinned.first { $0.recipe.isIdentity }
        let filmPresets = pinned.filter { $0.id != neutralPreset?.id }

        return HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let neutralPreset {
                        filterRollChip(neutralPreset)
                    }

                    // V3.0.1 `+ 偷色` Look DNA shortcut immediately visible in slot 1 right next to `原图`!
                    Button {
                        openFilmDNAExtractorSheet()
                    } label: {
                        VStack(spacing: 4) {
                            ZStack {
                                Circle()
                                    .fill(Color("AccentColor").opacity(0.18))
                                    .frame(width: 34, height: 34)
                                Image(systemName: "eyedropper.halffull")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(Color("AccentColor"))
                            }
                            .overlay(
                                Circle()
                                    .strokeBorder(Color("AccentColor").opacity(0.78), style: StrokeStyle(lineWidth: 1.1, dash: [3, 2]))
                            )
                            .rotationEffect(iconRotationAngle)
                            .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)

                            Text("+ 偷色")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(Color("AccentColor"))
                                .lineLimit(1)
                        }
                        .frame(minWidth: 48, minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("偷光偷色，从剧照提取专属胶片")

                    ForEach(filmPresets) { preset in
                        filterRollChip(preset)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 8)
            }

            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 0.8, height: 30)

            Button {
                openPresetLibraryHalfSheet()
            } label: {
                VStack(spacing: 4) {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.14))
                            .frame(width: 34, height: 34)
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .rotationEffect(iconRotationAngle)
                    .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)

                    Text("全部")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.80))
                        .lineLimit(1)
                }
                .frame(minWidth: 48, minHeight: 52)
                .contentShape(Rectangle())
                .padding(.leading, 6)
                .padding(.trailing, 12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开全部滤镜")
        }
    }

    internal func filterRollChip(_ preset: UserPresetDTO) -> some View {
        let isSelected = cameraEngine.activePresetID == preset.id
            || (preset.recipe.isIdentity && cameraEngine.activePresetID == nil && viewModel.activeCinemaLook == nil)
        return Button {
            selectFilterPreset(preset)
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    PresetColorSignatureSwatch(recipe: preset.recipe, filmDNA: preset.filmDNA)
                        .frame(width: 34, height: 34)
                        .clipShape(Circle())
                    if preset.recipe.isIdentity {
                        Image(systemName: "circle.slash")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.82))
                    } else if isSelected {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.75), radius: 2)
                    }

                    // Signature 3-dot palette accent for custom Look DNA film rolls
                    if let dna = preset.filmDNA {
                        VStack {
                            Spacer()
                            FilmDNASwatchDotsView(swatches: dna.swatches, dotSize: 4.5)
                                .padding(.horizontal, 3.5)
                                .padding(.vertical, 1.5)
                                .background(.black.opacity(0.75), in: Capsule())
                                .offset(y: 3)
                        }
                    }
                }
                .frame(width: 34, height: 34)
                .overlay(
                    Circle()
                        .strokeBorder(
                            isSelected ? Color("AccentColor") : Color.white.opacity(0.24),
                            lineWidth: isSelected ? 2.2 : 0.9
                        )
                )
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)

                Text(preset.name)
                    .font(.system(size: 10.5, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? Color("AccentColor") : .white.opacity(0.84))
                    .lineLimit(1)
            }
            .frame(minWidth: 48, minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    internal var galleryAndDarkroomButton: some View {
        Button {
            Task { await openLatestOrPhotosInDarkroom() }
        } label: {
            thumbnailBox
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                viewModel.showPhotosPicker = true
            } label: {
                Label("从相册选照片修图", systemImage: "photo.on.rectangle")
            }
            if !cameraEngine.burstBuffer.isEmpty {
                Button {
                    presentFullScreenCover(.burst)
                } label: {
                    Label("打开连拍挑片 (\(cameraEngine.burstBuffer.count)张)", systemImage: "square.stack.3d.down.right")
                }
            }
        }
        .accessibilityLabel("打开修图或系统相册")
    }

    internal var thumbnailBox: some View {
        ZStack {
            if let thumbnail = viewModel.cachedGalleryThumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .transaction { $0.animation = nil }
            } else {
                Color.white.opacity(0.12)
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 18))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .frame(width: 50, height: 50)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(0.35), lineWidth: 1.0)
        )
    }
    internal var subjectLassoButton: some View {
        let isHighlighted = viewModel.isSubjectSelectionMode || viewModel.lockedSubject != nil
        return Button {
            if viewModel.isSubjectSelectionMode {
                withAnimation(FuguangMotion.opticalSnap) {
                    viewModel.isSubjectSelectionMode = false
                }
            } else {
                enterSubjectSelectionMode()
            }
        } label: {
            Image(systemName: "scope")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isHighlighted ? FuguangColor.brassGold : FuguangColor.ivoryShutter.opacity(0.92))
                .fuguangGlassCircle(
                    size: 38,
                    accent: isHighlighted ? FuguangColor.brassGold : nil,
                    strokeWidth: isHighlighted ? FuguangMetric.activeStroke : FuguangMetric.hairline
                )
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(FuguangTactileButtonStyle())
        .disabled(cameraEngine.authorizationStatus == .denied || cameraEngine.authorizationStatus == .restricted)
        .accessibilityLabel(viewModel.isSubjectSelectionMode ? "取消圈选主角" : "圈选拍摄主角")
    }
    internal var filterIntensitySliderBar: some View {
        HStack(spacing: 10) {
            Text("滤镜浓淡")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.75))
            Slider(
                value: Binding(
                    get: { cameraEngine.filterIntensity },
                    set: { cameraEngine.setFilterIntensity($0) }
                ),
                in: 0.0...1.0
            )
            .tint(Color("AccentColor"))
            Text("\(Int((cameraEngine.filterIntensity * 100).rounded()))%")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(Color("AccentColor"))
                .frame(width: 34, alignment: .trailing)
        }
        .padding(.horizontal, 18)
    }
}

// MARK: - Isolated ~0Hz Shutter Halo Leaf (Observes ONLY `AlignmentBadgeModel.isAligned`!)

@MainActor
internal struct AlignedShutterButton: View {
    @ObservedObject var alignmentBadge: AlignmentBadgeModel
    let isCapturingPhoto: Bool
    let isCapturingBurst: Bool
    let isCountingDown: Bool
    let isDisabled: Bool
    let enableHaptics: Bool
    let onSingleCapture: () -> Void
    let onBurstCapture: () -> Void

    var body: some View {
        ProShutterButton(
            isCapturingPhoto: isCapturingPhoto,
            isCapturingBurst: isCapturingBurst,
            isCountingDown: isCountingDown,
            isAligned: alignmentBadge.isAligned,
            isDisabled: isDisabled,
            enableHaptics: enableHaptics,
            onSingleCapture: onSingleCapture,
            onBurstCapture: onBurstCapture
        )
    }
}
// MARK: - Unfreezable @GestureState Tactile Shutter Button (Drag-Out Cancel <= 52pt!)

@MainActor
internal struct ProShutterButton: View {
    let isCapturingPhoto: Bool
    let isCapturingBurst: Bool
    let isCountingDown: Bool
    let isAligned: Bool
    let isDisabled: Bool
    let enableHaptics: Bool
    let onSingleCapture: () -> Void
    let onBurstCapture: () -> Void

    @GestureState private var isFingerDown: Bool = false
    @State private var holdProgress: CGFloat = 0.0
    @State private var didFireBurst: Bool = false
    @State private var handledNormalEnd: Bool = false
    @State private var holdTask: Task<Void, Never>?

    private let opticalJade = FuguangColor.opticalJade

    var body: some View {
        ZStack {
            // Luminous optical jade halo ring ONLY when aligned (inner disk stays refined ivory!)
            if isAligned && !isCountingDown {
                Circle()
                    .stroke(opticalJade.opacity(0.65), lineWidth: 2.0)
                    .frame(width: 82, height: 82)
                    .shadow(color: opticalJade.opacity(0.45), radius: 10)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
            }

            // Machined Leica outer double-bezel
            Circle()
                .strokeBorder(
                    isCountingDown ? FuguangColor.opticalCrimson : (isAligned ? opticalJade : FuguangColor.ivoryShutter.opacity(0.92)),
                    lineWidth: FuguangMetric.bezelStroke
                )
                .frame(width: 72, height: 72)

            if holdProgress > 0.01 {
                Circle()
                    .trim(from: 0, to: holdProgress)
                    .stroke(FuguangColor.brassGold, style: StrokeStyle(lineWidth: 3.0, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 72, height: 72)
            }

            if isCountingDown {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(FuguangColor.opticalCrimson)
                    .frame(width: 26, height: 26)
            } else {
                Circle()
                    .fill(isCapturingBurst ? FuguangColor.brassGold : FuguangColor.ivoryShutter)
                    .frame(width: 60, height: 60)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.82), Color.black.opacity(0.18)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                    )
                    .scaleEffect((isFingerDown || isCapturingPhoto) ? 0.87 : 1.0)
                    .animation(FuguangMotion.mechanicalShutter, value: isFingerDown)
                    .animation(FuguangMotion.mechanicalShutter, value: isCapturingPhoto)
            }
        }
        .frame(width: 86, height: 86)
        .opacity(isDisabled ? 0.38 : 1.0)
        .contentShape(Circle())
        .animation(FuguangMotion.mechanicalShutter, value: isAligned)
        .allowsHitTesting(!isDisabled)
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($isFingerDown) { _, state, _ in
                    state = true
                }
                .onEnded { value in
                    handledNormalEnd = true
                    holdTask?.cancel()
                    holdTask = nil
                    let firedBurst = didFireBurst
                    didFireBurst = false
                    withAnimation(.easeOut(duration: 0.15)) {
                        holdProgress = 0.0
                    }
                    let dx = value.location.x - 43.0
                    let dy = value.location.y - 43.0
                    if !firedBurst && hypot(dx, dy) <= 52.0 {
                        onSingleCapture()
                    }
                }
        )
        .onChange(of: isFingerDown) { _, isDown in
            if isDown {
                handledNormalEnd = false
                didFireBurst = false
                holdProgress = 0.0

                if enableHaptics {
                    let gen = UIImpactFeedbackGenerator(style: .light)
                    gen.prepare()
                    gen.impactOccurred()
                }

                guard !isCountingDown else { return }

                holdTask?.cancel()
                holdTask = Task { @MainActor in
                    let holdDuration: Double = 0.36
                    let steps = 18
                    let stepNs = UInt64((holdDuration / Double(steps)) * 1_000_000_000)
                    for step in 1...steps {
                        try? await Task.sleep(nanoseconds: stepNs)
                        guard !Task.isCancelled, isFingerDown else { return }
                        withAnimation(.linear(duration: 0.02)) {
                            holdProgress = CGFloat(step) / CGFloat(steps)
                        }
                    }
                    guard !Task.isCancelled, isFingerDown else { return }
                    didFireBurst = true
                    if enableHaptics {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }
                    onBurstCapture()
                }
            } else if !handledNormalEnd {
                holdTask?.cancel()
                holdTask = nil
                didFireBurst = false
                withAnimation(.easeOut(duration: 0.15)) {
                    holdProgress = 0.0
                }
            }
        }
        .onDisappear {
            holdTask?.cancel()
            holdTask = nil
            didFireBurst = false
            holdProgress = 0.0
        }
        .accessibilityLabel(isCountingDown ? "取消定时拍摄" : "快门：轻点拍照，按住连拍")
    }
}
