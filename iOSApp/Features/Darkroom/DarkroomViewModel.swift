import Combine
@preconcurrency import CoreImage
import Foundation
import FuguangCore
import SwiftUI
@preconcurrency import UIKit

/// `@MainActor` business & rendering pipeline state for `DarkroomScreen`.
///
/// Separates non-destructive `ColorRecipe` history, GPU preview/thumbnail materialization,
/// Master Contact Sheet (`一拍三境`) variants, multi-turn AI chat history, and export state
/// cleanly from SwiftUI view chrome. Non-rendered pipeline caches and tasks stay plain stored
/// properties (NOT `@Published`) to avoid redundant SwiftUI body invalidations.
@MainActor
public final class DarkroomViewModel: ObservableObject {

    // MARK: - Published Grading, Preview, Contact Sheet & AI State

    @Published public var activeRecipe: ColorRecipe
    @Published public var selectedPresetID: UUID?
    @Published public var selectedPresetBaseRecipe: ColorRecipe?
    @Published public var filterStrength: Double = 1.0
    @Published public var recipeHistory: [ColorRecipe] = []
    @Published public var redoHistory: [ColorRecipe] = []
    @Published public var chatHistory: [ChatTurnDTO]

    @Published public var originalPreviewImage: UIImage?
    @Published public var gradedPreviewImage: UIImage?
    @Published public var presetThumbnails: [UUID: UIImage] = [:]

    @Published public var isGeneratingAI: Bool = false
    @Published public var isGeneratingContactSheet: Bool = false
    @Published public var contactSheetResult: MasterContactSheetResult?
    @Published public var contactSheetImages: [String: UIImage] = [:]
    @Published public var isRenderingPreview: Bool = false
    @Published public var isExporting: Bool = false

    @Published public var statusToast: String?
    @Published public var errorBanner: String?

    // MARK: - Non-Published Pipeline Caches & Background Tasks (0Hz SwiftUI Cost)

    internal var preFilterStrengthSnapshot: ColorRecipe?
    internal var preSliderRecipeSnapshot: ColorRecipe?
    internal var activeAssetLocalID: String?
    /// Materialized `<= 1800px` working `CIImage` eliminating 48MP re-demosaic & OOM.
    internal var workingBaseCIImage: CIImage?
    internal var resolvedMasks: SemanticMasks?
    internal var contactSheetGeneration: UInt64 = 0
    internal var renderTask: Task<Void, Never>?
    internal var thumbnailTask: Task<Void, Never>?
    internal var contactSheetTask: Task<Void, Never>?
    internal let visionMaskEngine = VisionMaskEngine()

    // MARK: - Init

    public init(input: DarkroomSessionInput) {
        self.activeRecipe = input.initialRecipe
        self.chatHistory = input.initialChatHistory
        self.activeAssetLocalID = input.phAssetLocalID
        self.resolvedMasks = input.semanticMasks
    }

    // MARK: - Cohesive Recipe History & Lifecycle Helpers

    @discardableResult
    public func undoRecipe() -> Bool {
        guard let previous = recipeHistory.popLast() else { return false }
        redoHistory.append(activeRecipe)
        activeRecipe = previous
        selectedPresetID = nil
        selectedPresetBaseRecipe = nil
        return true
    }

    @discardableResult
    public func redoRecipe() -> Bool {
        guard let next = redoHistory.popLast() else { return false }
        recipeHistory.append(activeRecipe)
        activeRecipe = next
        selectedPresetID = nil
        selectedPresetBaseRecipe = nil
        return true
    }

    public func cancelBackgroundTasks() {
        renderTask?.cancel()
        renderTask = nil
        thumbnailTask?.cancel()
        thumbnailTask = nil
        contactSheetTask?.cancel()
        contactSheetTask = nil
    }

    public func showToast(_ message: String) {
        statusToast = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard let self, self.statusToast == message else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self.statusToast = nil
            }
        }
    }
}
