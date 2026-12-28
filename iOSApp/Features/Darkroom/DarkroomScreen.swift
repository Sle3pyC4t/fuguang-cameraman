@preconcurrency import CoreImage
import ImageIO
import LuminaCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

/// Input payload handed into `DarkroomScreen` from either a fresh camera capture or Apple Photos.
public struct DarkroomSessionInput: Identifiable, @unchecked Sendable {
    public let id: UUID
    public var phAssetLocalID: String?
    public let imageData: Data
    public let isRAW: Bool
    public let isProRAW: Bool
    public let telemetry: CameraTelemetry?
    public let semanticMasks: SemanticMasks?
    public let depthDataImage: CIImage?
    public let virtualApertureBlurRadius: Double
    public let initialRecipe: ColorRecipe
    public let initialChatHistory: [ChatTurnDTO]
    /// Optional in-flight PhotoKit save task started right after shutter so Darkroom opens in <16ms
    /// and attaches the resulting `phAssetLocalID` asynchronously (zero open freeze, zero duplicate saves).
    public let pendingAssetSaveTask: Task<String?, Never>?

    public init(
        id: UUID = UUID(),
        phAssetLocalID: String? = nil,
        imageData: Data,
        isRAW: Bool,
        isProRAW: Bool = false,
        telemetry: CameraTelemetry? = nil,
        semanticMasks: SemanticMasks? = nil,
        depthDataImage: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0,
        initialRecipe: ColorRecipe = .identity,
        initialChatHistory: [ChatTurnDTO] = [],
        pendingAssetSaveTask: Task<String?, Never>? = nil
    ) {
        self.id = id
        self.phAssetLocalID = phAssetLocalID
        self.imageData = imageData
        self.isRAW = isRAW
        self.isProRAW = isProRAW
        self.telemetry = telemetry
        self.semanticMasks = semanticMasks
        self.depthDataImage = depthDataImage
        self.virtualApertureBlurRadius = virtualApertureBlurRadius
        self.initialRecipe = initialRecipe
        self.initialChatHistory = initialChatHistory
        self.pendingAssetSaveTask = pendingAssetSaveTask
    }

    public static func fromCapturedPhoto(
        _ photo: CapturedPhoto,
        phAssetLocalID: String? = nil,
        existingProject: PhotoProjectDTO? = nil,
        pendingAssetSaveTask: Task<String?, Never>? = nil
    ) -> DarkroomSessionInput {
        DarkroomSessionInput(
            id: photo.id,
            phAssetLocalID: phAssetLocalID ?? existingProject?.phAssetLocalID,
            imageData: photo.imageData,
            isRAW: photo.isRAW,
            isProRAW: photo.isProRAW,
            telemetry: photo.telemetry,
            semanticMasks: photo.semanticMasks,
            depthDataImage: photo.depthDataImage,
            virtualApertureBlurRadius: photo.virtualApertureBlurRadius,
            initialRecipe: existingProject?.currentRecipe ?? photo.appliedRecipe,
            initialChatHistory: existingProject?.chatHistory ?? [],
            pendingAssetSaveTask: pendingAssetSaveTask
        )
    }

    public static func fromLoadedAsset(
        _ asset: LoadedPhotoAsset,
        existingProject: PhotoProjectDTO? = nil
    ) -> DarkroomSessionInput {
        DarkroomSessionInput(
            phAssetLocalID: asset.phAssetLocalID,
            imageData: asset.imageData,
            isRAW: asset.isRAW,
            isProRAW: asset.isRAW,
            telemetry: existingProject?.telemetry,
            semanticMasks: nil,
            depthDataImage: nil,
            virtualApertureBlurRadius: 0.0,
            initialRecipe: existingProject?.currentRecipe ?? asset.savedRecipe ?? .identity,
            initialChatHistory: existingProject?.chatHistory ?? []
        )
    }
}

/// V2.2 Final Post-Capture Editor ("Look Pro, Operate Like a Fool"):
/// - Proportional keyboard-safe Portrait & side-by-side Landscape layout using `AnyLayout` (zero identity teardown on rotation).
/// - Clean top bar (`关闭 | 修图 | 保存 ···`), floating canvas Undo/Redo pills (`44×44`), `@GestureState` `按住对比` (`44×44`),
///   and bounded pinch/pan disabled cleanly at `1.0x`.
/// - Zero background Metal GPU execution (`scenePhase` cancellation), single-demosaic materialized working preview + 160px
///   preset thumbnails + fast AI JPEG upload, Undo snapshots on filter strength slider, and 1-tap Settings recovery on errors.
@MainActor
public struct DarkroomScreen: View {
    internal enum BottomTab: String, CaseIterable, Identifiable {
        case filters = "滤镜"
        case aiEdit = "AI 修图"
        case adjust = "微调"

        var id: String { rawValue }
    }

    public let input: DarkroomSessionInput
    @ObservedObject public var settings: AppSettings
    public let updateChecker: AppUpdateChecker
    public let capabilities: CameraCapabilityProfile
    public let deepSeekClient: DeepSeekClient
    public let photoExporter: PhotoExportActor
    @ObservedObject public var speechRecognizer: SpeechCommandRecognizer
    @ObservedObject public var persistenceStore: LuminaPersistenceStore
    public let burstFrames: [CapturedPhoto]
    public let onOpenBurstPicker: (() -> Void)?
    public let onReplacePhoto: ((DarkroomSessionInput) -> Void)?

    @Environment(\.dismiss) internal var dismiss
    @Environment(\.scenePhase) internal var scenePhase

    @State internal var activeRecipe: ColorRecipe
    @State internal var selectedPresetID: UUID?
    @State internal var selectedPresetBaseRecipe: ColorRecipe?
    @State internal var filterStrength: Double = 1.0
    @State internal var preFilterStrengthSnapshot: ColorRecipe?
    @State internal var recipeHistory: [ColorRecipe] = []
    @State internal var redoHistory: [ColorRecipe] = []
    @State internal var preSliderRecipeSnapshot: ColorRecipe?
    @State internal var chatHistory: [ChatTurnDTO]
    @State internal var activeAssetLocalID: String?

    // Materialized <=1800px working CIImage eliminating 48MP re-demosaic & OOM
    @State internal var workingBaseCIImage: CIImage?
    @State internal var originalPreviewImage: UIImage?
    @State internal var gradedPreviewImage: UIImage?
    @State internal var presetThumbnails: [UUID: UIImage] = [:]
    @State internal var resolvedMasks: SemanticMasks?

    @GestureState internal var isComparingOriginal: Bool = false
    @State internal var zoomScale: CGFloat = 1.0
    @State internal var lastZoomScale: CGFloat = 1.0
    @State internal var panOffset: CGSize = .zero
    @State internal var lastPanOffset: CGSize = .zero

    @State internal var selectedTab: BottomTab = .filters
    @State internal var promptInput: String = ""
    @State internal var isGeneratingAI: Bool = false
    @State internal var isGeneratingContactSheet: Bool = false
    @State internal var contactSheetGeneration: UInt64 = 0
    @State internal var contactSheetResult: MasterContactSheetResult?
    @State internal var contactSheetImages: [String: UIImage] = [:]
    @State internal var showMasterContactSheet: Bool = false
    @State internal var showAIChatComposer: Bool = false
    @State internal var isRenderingPreview: Bool = false
    @State internal var isExporting: Bool = false
    @State internal var showVoiceOverlay: Bool = false
    @State internal var showSavePresetAlert: Bool = false
    @State internal var showPhotosPicker: Bool = false
    @State internal var showSettingsSheet: Bool = false
    @State internal var showMissingKeyPrompt: Bool = false
    @State internal var showPhotosPermissionAlert: Bool = false
    @State internal var showMicPermissionAlert: Bool = false
    @State internal var pickedPhotoItem: PhotosPickerItem?
    @State internal var presetNameDraft: String = ""
    @State internal var pinNewPresetToViewfinder: Bool = true
    @State internal var statusToast: String?
    @State internal var errorBanner: String?

    @State internal var renderTask: Task<Void, Never>?
    @State internal var thumbnailTask: Task<Void, Never>?
    @State internal var contactSheetTask: Task<Void, Never>?
    internal let visionMaskEngine = VisionMaskEngine()

    public init(
        input: DarkroomSessionInput,
        settings: AppSettings,
        updateChecker: AppUpdateChecker = AppUpdateChecker(),
        capabilities: CameraCapabilityProfile = .iPhone16Main,
        deepSeekClient: DeepSeekClient,
        photoExporter: PhotoExportActor = .shared,
        speechRecognizer: SpeechCommandRecognizer,
        persistenceStore: LuminaPersistenceStore,
        burstFrames: [CapturedPhoto] = [],
        onOpenBurstPicker: (() -> Void)? = nil,
        onReplacePhoto: ((DarkroomSessionInput) -> Void)? = nil
    ) {
        self.input = input
        self.settings = settings
        self.updateChecker = updateChecker
        self.capabilities = capabilities
        self.deepSeekClient = deepSeekClient
        self.photoExporter = photoExporter
        self.speechRecognizer = speechRecognizer
        self.persistenceStore = persistenceStore
        self.burstFrames = burstFrames
        self.onOpenBurstPicker = onOpenBurstPicker
        self.onReplacePhoto = onReplacePhoto
        _activeRecipe = State(initialValue: input.initialRecipe)
        _chatHistory = State(initialValue: input.initialChatHistory)
        _activeAssetLocalID = State(initialValue: input.phAssetLocalID)
        _resolvedMasks = State(initialValue: input.semanticMasks)
    }

    public var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let isLandscape = proxy.size.width > proxy.size.height
                let isKeyboardCompactPortrait = !isLandscape && proxy.size.height < 460
                let portraitPanelHeight = isKeyboardCompactPortrait
                    ? max(190, proxy.size.height * 0.62)
                    : min(290, max(230, proxy.size.height * 0.39))

                let layout = isLandscape
                    ? AnyLayout(HStackLayout(spacing: 0))
                    : AnyLayout(VStackLayout(spacing: 0))

                layout {
                    // Persistent Preview Pane (same SwiftUI identity across Portrait <-> Landscape)
                    VStack(spacing: 0) {
                        if let exifLine = formattedExifCaption, !isKeyboardCompactPortrait {
                            exifCaptionBar(exifLine)
                        }
                        previewCanvas
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(
                        width: isLandscape ? max(240, proxy.size.width * 0.54) : nil,
                        height: isLandscape ? proxy.size.height : max(110, proxy.size.height - portraitPanelHeight - 1)
                    )

                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(
                            width: isLandscape ? 0.8 : nil,
                            height: isLandscape ? nil : 0.8
                        )

                    // Persistent Controls Pane (keeps ManualSlidersSheet state intact across rotation!)
                    VStack(spacing: 0) {
                        tabSelectorBar
                        activeTabPanel
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(
                        width: isLandscape ? max(240, proxy.size.width - max(240, proxy.size.width * 0.54) - 1) : nil,
                        height: isLandscape ? proxy.size.height : portraitPanelHeight
                    )
                    .background(Color(white: 0.08))
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("修图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Clean 393pt-safe top bar: `关闭 | 修图 | 保存 ···` (Undo/Redo float subtly on canvas; 换一张 in `···`)
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        dismiss()
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task { await exportNonDestructive() }
                    } label: {
                        if isExporting {
                            ProgressView()
                                .tint(Color("AccentColor"))
                        } else {
                            Text("保存")
                                .fontWeight(activeRecipe.isIdentity ? .semibold : .bold)
                                .foregroundStyle(activeRecipe.isIdentity ? .white.opacity(0.90) : Color("AccentColor"))
                        }
                    }
                    .disabled(isExporting)

                    Menu {
                        if onReplacePhoto != nil {
                            Button {
                                showPhotosPicker = true
                            } label: {
                                Label("换一张照片", systemImage: "photo.on.rectangle")
                            }
                            Divider()
                        }

                        Button {
                            Task { await exportAsNewCopy(format: .heic) }
                        } label: {
                            Label("另存为新照片", systemImage: "photo.badge.plus")
                        }

                        Button {
                            Task { await exportAsNewCopy(format: .jpeg) }
                        } label: {
                            Label("导出通用 JPEG", systemImage: "doc.richtext")
                        }

                        Divider()

                        Button {
                            let defaultName = (activeRecipe.styleName.isEmpty || activeRecipe.styleName == "Original" || activeRecipe.styleName == "原图")
                                ? "我的滤镜"
                                : activeRecipe.styleName
                            presetNameDraft = defaultName
                            showSavePresetAlert = true
                        } label: {
                            Label("存为我的滤镜", systemImage: "camera.filters")
                        }

                        if !burstFrames.isEmpty, let onOpenBurstPicker {
                            Divider()
                            Button {
                                onOpenBurstPicker()
                            } label: {
                                Label("返回连拍挑片 (\(burstFrames.count)张)", systemImage: "square.stack.3d.down.right")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.white.opacity(0.88))
                    }
                    .disabled(isExporting)
                }
            }
            .photosPicker(
                isPresented: $showPhotosPicker,
                selection: $pickedPhotoItem,
                matching: .images,
                photoLibrary: .shared()
            )
            .onChange(of: pickedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task { await replacePhotoFromPicker(newItem) }
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsView(
                    settings: settings,
                    updateChecker: updateChecker,
                    capabilities: capabilities,
                    deepSeekClient: deepSeekClient
                )
            }
            .sheet(isPresented: $showMasterContactSheet) {
                MasterContactSheetView(
                    variants: contactSheetResult?.variants ?? [],
                    curatorNote: contactSheetResult?.curatorNote ?? "",
                    renderedImages: contactSheetImages,
                    isRendering: isGeneratingContactSheet,
                    isExporting: isExporting,
                    feedbackToast: statusToast,
                    errorMessage: errorBanner,
                    onDismissError: {
                        errorBanner = nil
                    },
                    onSelectVariant: { variant in
                        applyMasterPrintVariant(variant)
                    },
                    onExportVariant: { variant in
                        Task { await exportMasterPrintVariantLossless(variant) }
                    },
                    onRegenerate: {
                        Task { await generateAndPresentMasterContactSheet() }
                    },
                    onDismiss: {
                        showMasterContactSheet = false
                    }
                )
                .presentationDetents([.large])
            }
            .alert("存为我的滤镜", isPresented: $showSavePresetAlert) {
                TextField("给滤镜起个名字", text: $presetNameDraft)
                Button("取消", role: .cancel) {}
                Button("保存并固定常用") {
                    pinNewPresetToViewfinder = true
                    saveCurrentRecipeAsPreset()
                }
                Button("仅存入全部滤镜") {
                    pinNewPresetToViewfinder = false
                    saveCurrentRecipeAsPreset()
                }
            } message: {
                Text("保存后可在拍照界面一键实时套用同款效果。")
            }
            .alert("需要相册保存权限", isPresented: $showPhotosPermissionAlert) {
                Button("去系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("请在系统「设置 → Lumina → 照片」中允许读写相册，再点保存。")
            }
            .alert("需要麦克风与语音权限", isPresented: $showMicPermissionAlert) {
                Button("去系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("请在系统「设置 → Lumina」中开启麦克风和语音识别权限。")
            }
            .task(id: input.id) {
                async let attachTask: Void = attachPendingAssetLocalIDIfNeeded()
                await loadInitialImagesAndMasks()
                _ = await attachTask
            }
            .onChange(of: activeRecipe) { _, _ in
                if scenePhase == .active {
                    schedulePreviewRender()
                }
            }
            // P0-B fix: NEVER submit Metal GPU work while backgrounded!
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    renderTask?.cancel()
                    renderTask = nil
                    thumbnailTask?.cancel()
                    thumbnailTask = nil
                    contactSheetGeneration &+= 1
                    contactSheetTask?.cancel()
                    contactSheetTask = nil
                    isGeneratingContactSheet = false
                } else {
                    schedulePreviewRender()
                    if let working = workingBaseCIImage, presetThumbnails.count < persistenceStore.presets.count {
                        startRealFilterThumbnailGeneration(from: working)
                    }
                }
            }
            .onChange(of: settings.hasAPIKey) { _, hasKey in
                if hasKey {
                    showMissingKeyPrompt = false
                }
            }
            .onDisappear {
                renderTask?.cancel()
                thumbnailTask?.cancel()
                contactSheetTask?.cancel()
                if speechRecognizer.isListening {
                    speechRecognizer.cancelListening()
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var formattedExifCaption: String? {
        guard let t = input.telemetry else { return nil }
        let apertureStr = abs(t.aperture - 1.48) < 0.02 ? "ƒ/1.48" : String(format: "ƒ/%.1f", t.aperture)
        let formatBadge = input.isProRAW ? " · ProRAW" : (input.isRAW ? " · RAW" : "")
        return "\(t.equivalentFocalLengthMM)mm · \(apertureStr) · \(t.formattedShutterSpeed) · ISO \(Int(t.iso.rounded()))\(formatBadge)"
    }

    private func exifCaptionBar(_ exifLine: String) -> some View {
        Text(exifLine)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.60))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 12)
            .padding(.top, 5)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity)
            .background(Color.black)
    }

    @ViewBuilder
    private var activeTabPanel: some View {
        switch selectedTab {
        case .filters:
            filtersTabPanel
        case .aiEdit:
            aiDarkroomPanel
        case .adjust:
            ManualSlidersSheet(
                recipe: $activeRecipe,
                hasSemanticMasks: !(resolvedMasks?.isEmpty ?? true),
                defaultExpandedPro: settings.isProMode,
                onEditingBegan: {
                    if preSliderRecipeSnapshot == nil {
                        preSliderRecipeSnapshot = activeRecipe
                    }
                },
                onCommitChange: {
                    if let snapshot = preSliderRecipeSnapshot, snapshot != activeRecipe {
                        recipeHistory.append(snapshot)
                        redoHistory.removeAll()
                    }
                    preSliderRecipeSnapshot = nil
                    selectedPresetID = nil
                    selectedPresetBaseRecipe = nil
                    persistProjectSnapshot()
                }
            )
        }
    }


    internal func undoRecipe() {
        guard let previous = recipeHistory.popLast() else { return }
        redoHistory.append(activeRecipe)
        selectedPresetID = nil
        selectedPresetBaseRecipe = nil
        activeRecipe = previous
        persistProjectSnapshot()
    }

    internal func redoRecipe() {
        guard let next = redoHistory.popLast() else { return }
        recipeHistory.append(activeRecipe)
        selectedPresetID = nil
        selectedPresetBaseRecipe = nil
        activeRecipe = next
        persistProjectSnapshot()
    }


    internal func showToast(_ message: String) {
        statusToast = message
        Task {
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if statusToast == message {
                statusToast = nil
            }
        }
    }
}
