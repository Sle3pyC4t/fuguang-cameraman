import Combine
import Foundation
import FuguangCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

/// Parent-owned `@MainActor` session & business state for `ViewfinderScreen`.
///
/// **Critical 0Hz Invariant**:
/// `ViewfinderViewModel` NEVER subscribes to `MotionGuidanceTracker` (20–60Hz gyro updates remain
/// strictly isolated inside `MotionGuidanceCenterLeafView.swift` and ~0Hz `AlignmentBadgeModel`).
/// Non-rendered concurrency tasks, sequence counters, and internal queues are intentionally plain
/// stored properties (NOT `@Published`) so bookkeeping never triggers SwiftUI body re-evaluations.
@MainActor
public final class ViewfinderViewModel: ObservableObject {

    // MARK: - Supporting Modes & Sheet/Cover Routing Types

    public enum SelfTimerDuration: Int, CaseIterable, Sendable {
        case off = 0
        case three = 3
        case ten = 10

        public var next: SelfTimerDuration {
            switch self {
            case .off: return .three
            case .three: return .ten
            case .ten: return .off
            }
        }

        public var badgeLabel: String? {
            switch self {
            case .off: return nil
            case .three: return "3s"
            case .ten: return "10s"
            }
        }
    }

    public enum ActiveFullScreenCover: Identifiable {
        case darkroom(DarkroomSessionInput)
        case burst

        public var id: String {
            switch self {
            case .darkroom(let input): return "darkroom-\(input.id.uuidString)"
            case .burst: return "burst"
            }
        }
    }

    public enum ActiveModalSheet: String, Identifiable, Sendable {
        case settings
        case presetLibrary
        case filmDNAExtractor

        public var id: String { rawValue }
    }

    // MARK: - Published Director, Subject Alignment & Cinema Look State

    @Published public var isAnalyzingDirector: Bool = false
    @Published public var isSlowNetworkAnalyzing: Bool = false
    @Published public var directorErrorToast: String?
    @Published public var showMissingKeyBanner: Bool = false
    @Published public var showVoiceCommandOverlay: Bool = false

    @Published public var isSubjectSelectionMode: Bool = false
    @Published public var lockedSubject: UserSubjectSelection?
    @Published public var detectedSubjectName: String?
    @Published public var detectedSubjectBox: NormalizedRect?
    @Published public var confirmedSubjectFlashToken: UUID = UUID()
    @Published public var pendingCandidates: [SubjectCandidate] = []

    @Published public var isLiveCinemaLookEnabled: Bool = true
    @Published public var isLiveCinemaLookDismissedForScene: Bool = false
    @Published public var activeCinemaLook: CinemaLookDirective?
    @Published public var activeOpticalIntent: OpticalIntent?
    @Published public var cinemaWhisperText: String?
    @Published public var activeHiddenFrame: HiddenFrameSuggestion?

    private static let cameraModeDefaultsKey = "com.fuguang.cameraman.settings.cameraMode"

    // MARK: - Published Mode, Capture & Modal Routing State

    @Published public var appCameraMode: ViewfinderScreen.FuguangMode = .aiPhotographer {
        didSet {
            UserDefaults.standard.set(appCameraMode.rawValue, forKey: Self.cameraModeDefaultsKey)
        }
    }
    @Published public var dismissedDockKitPrompt: Bool = false
    @Published public var selfTimer: SelfTimerDuration = .off
    @Published public var countdownRemaining: Int?

    /// Cached gallery thumbnail updated ONLY when `lastCapturedPhoto.id` changes (zero per-frame allocation).
    @Published public var cachedGalleryThumbnail: UIImage?
    @Published public var presetLibrarySampleImage: UIImage?
    @Published public var activeCover: ActiveFullScreenCover?
    @Published public var activeSheet: ActiveModalSheet?
    @Published public var showPhotosPicker: Bool = false
    @Published public var selectedPhotoPickerItem: PhotosPickerItem?

    // MARK: - Non-Published Internal Concurrency Bookkeeping (0Hz SwiftUI Cost)

    internal var slowNetworkHintTask: Task<Void, Never>?
    internal var analysisGeneration: UInt64 = 0
    internal var captureSequence: UInt64 = 0
    internal var verificationGeneration: UInt64 = 0
    internal var verificationRound: Int = 0
    internal var verificationTask: Task<Void, Never>?
    internal var smartZoomVerifyTask: Task<Void, Never>?
    internal var autoSteadyOfflineBackoffUntil: Date?
    internal var missingKeyDismissTask: Task<Void, Never>?
    internal var focusReticleHideTask: Task<Void, Never>?
    internal var countdownTask: Task<Void, Never>?
    internal var lockedSubjectAnchor: MotionAttitudeSnapshot?
    internal var cinemaWhisperTask: Task<Void, Never>?
    internal var latestSavedAsset: (photoID: UUID, localID: String)?
    internal var pendingPhotoSave: (photoID: UUID, task: Task<String?, Never>)?
    internal var pendingCover: ActiveFullScreenCover?
    internal var pendingSheet: ActiveModalSheet?

    // MARK: - Init

    public init() {
        if let saved = UserDefaults.standard.string(forKey: Self.cameraModeDefaultsKey),
           let parsed = ViewfinderScreen.FuguangMode(rawValue: saved) {
            self.appCameraMode = parsed
        } else {
            self.appCameraMode = .aiPhotographer
        }
    }

    // MARK: - Computed Helpers

    public var hasAnyModalSheet: Bool {
        activeSheet != nil || showPhotosPicker
    }

    public var activeSubjectLabel: String? {
        if let name = detectedSubjectName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let name = lockedSubject?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return nil
    }

    public var isSubjectInteractionActive: Bool {
        isSubjectSelectionMode || !pendingCandidates.isEmpty
    }

    // MARK: - Cohesive State Transitions

    public func presentModalSheet(_ sheet: ActiveModalSheet) {
        if activeSheet == nil {
            activeSheet = sheet
        } else if activeSheet != sheet {
            pendingSheet = sheet
            activeSheet = nil
        }
    }

    public func promotePendingSheetIfNeeded() {
        guard activeSheet == nil, let next = pendingSheet else { return }
        pendingSheet = nil
        activeSheet = next
    }

    public func presentFullScreenCover(_ cover: ActiveFullScreenCover) {
        if activeCover == nil {
            activeCover = cover
        } else {
            pendingCover = cover
            activeCover = nil
        }
    }

    public func promotePendingCoverIfNeeded() {
        guard activeCover == nil, let next = pendingCover else { return }
        pendingCover = nil
        activeCover = next
    }

    public func clearSubjectAlignmentState() {
        isSubjectSelectionMode = false
        lockedSubject = nil
        lockedSubjectAnchor = nil
        detectedSubjectName = nil
        detectedSubjectBox = nil
        pendingCandidates = []
    }

    public func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownRemaining = nil
    }

    public func dismissMissingKeyBanner() {
        missingKeyDismissTask?.cancel()
        missingKeyDismissTask = nil
        withAnimation(.easeInOut(duration: 0.2)) {
            showMissingKeyBanner = false
        }
    }

    public func cancelAllTransientTasks() {
        slowNetworkHintTask?.cancel()
        slowNetworkHintTask = nil
        verificationTask?.cancel()
        verificationTask = nil
        smartZoomVerifyTask?.cancel()
        smartZoomVerifyTask = nil
        missingKeyDismissTask?.cancel()
        missingKeyDismissTask = nil
        focusReticleHideTask?.cancel()
        focusReticleHideTask = nil
        countdownTask?.cancel()
        countdownTask = nil
        cinemaWhisperTask?.cancel()
        cinemaWhisperTask = nil
    }
}
