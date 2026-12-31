@preconcurrency import AVFoundation
@preconcurrency import AVKit
import ImageIO
import FuguangCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

extension ViewfinderScreen {

    internal func resetLiveCinemaLookIfActive(markDismissedForScene: Bool) {
        if markDismissedForScene {
            viewModel.isLiveCinemaLookDismissedForScene = true
        }
        let hadLook = (viewModel.activeCinemaLook != nil)
        viewModel.activeCinemaLook = nil
        viewModel.activeOpticalIntent = nil
        viewModel.cinemaWhisperTask?.cancel()
        viewModel.cinemaWhisperText = nil
        if hadLook {
            cameraEngine.animateLivePreviewRecipe(
                to: .identity,
                presetID: UserPresetDTO.originalPresetID,
                intensity: 1.0,
                duration: 0.35
            )
            FuguangHapticsEngine.shared.playFilmRollDetent()
        }
    }

    /// Extracts a crisp, whole-word Chinese title (`<= 6` chars) for the calm Cinema Autopilot chip,
    /// falling back to the clean LUT stock name so captions are NEVER sliced mid-word (`清透纪实·白`).
    internal func cleanCinemaPillTitle(for look: CinemaLookDirective) -> String {
        let caption = look.moodCaption.trimmingCharacters(in: .whitespacesAndNewlines)
        let separators = CharacterSet(charactersIn: "·・，,、 ")
        if let firstSegment = caption
            .components(separatedBy: separators)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !firstSegment.isEmpty,
           firstSegment.count <= 6 {
            return firstSegment
        }

        switch look.lutID {
        case "fuji_classic_chrome": return "富士经典"
        case "kodak_portra_400": return "柯达暖调"
        case "ricoh_positive": return "理光街头"
        case "cinestill_800t": return "港风青橙"
        case "leica_monochrom": return "徕卡黑白"
        default:
            if !look.lutID.isEmpty,
               let dnaPreset = persistenceStore.presets.first(where: { $0.filmDNA?.lutID == look.lutID }) {
                return String(dnaPreset.name.prefix(6))
            }
            return "电影氛围"
        }
    }

    internal func flashCinemaWhisper(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.cinemaWhisperTask?.cancel()
        withAnimation(.easeOut(duration: 0.22)) {
            viewModel.cinemaWhisperText = trimmed
        }
        viewModel.cinemaWhisperTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) {
                if viewModel.cinemaWhisperText == trimmed {
                    viewModel.cinemaWhisperText = nil
                }
            }
        }
    }

    internal func acceptHiddenFrame(_ frame: HiddenFrameSuggestion) {
        let portraitFocus = MotionMath.uprightNormalizedPointToPortrait(
            frame.box.center,
            orientation: orientationModel.physicalOrientation
        )
        let targetAspect: CaptureAspectRatio? = (frame.recommendedAspect == .original)
            ? nil
            : CaptureAspectRatio.from(preset: frame.recommendedAspect)

        withAnimation(.easeOut(duration: 0.16)) {
            viewModel.activeHiddenFrame = nil
        }
        cancelVerificationAndResetRound()
        motionTracker.clearGuidance()

        cameraEngine.applyHiddenFrame(
            zoomFactor: frame.recommendedZoom,
            aspectRatio: targetAspect,
            portraitFocusPoint: portraitFocus
        )

        let label = frame.tag.isEmpty ? "已切入隐藏大师构图" : "已切入 · \(frame.tag)"
        flashCinemaWhisper(label)
    }
    internal func enterSubjectSelectionMode() {
        if !settings.hasConfiguredAIKey {
            presentMissingKeyBanner()
            return
        }
        if settings.enableHaptics {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        cancelVerificationAndResetRound()
        cancelInFlightDirectorAnalysis()
        viewModel.activeHiddenFrame = nil
        motionTracker.clearGuidance()
        viewModel.pendingCandidates = []
        withAnimation(.snappy(duration: 0.18)) {
            viewModel.isSubjectSelectionMode = true
        }
    }

    internal func handleCandidateSelected(_ candidate: SubjectCandidate) {
        if settings.enableHaptics {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        let selection = UserSubjectSelection(
            name: candidate.name,
            normalizedBox: candidate.box,
            normalizedPoint: candidate.box.center,
            mode: .candidateTap
        ).clamped()
        commitSubjectSelection(selection)
    }

    internal func handleUserSelectionCompleted(_ selection: UserSubjectSelection) {
        if settings.enableHaptics {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        withAnimation(.snappy(duration: 0.16)) {
            viewModel.isSubjectSelectionMode = false
        }
        commitSubjectSelection(selection)
    }

    internal func commitSubjectSelection(_ selection: UserSubjectSelection) {
        viewModel.pendingCandidates = []
        viewModel.lockedSubject = selection
        viewModel.detectedSubjectName = selection.name
        viewModel.detectedSubjectBox = selection.normalizedBox
        viewModel.confirmedSubjectFlashToken = UUID()

        let anchor = motionTracker.currentAttitudeSnapshot()
        viewModel.lockedSubjectAnchor = anchor
        motionTracker.setSubjectDriftAnchor(anchor, thresholdDegrees: 35.0)

        // Focus & expose hardware lens directly onto the user's selected subject!
        let portraitPt = MotionMath.uprightNormalizedPointToPortrait(
            selection.normalizedPoint,
            orientation: orientationModel.physicalOrientation
        )
        cameraEngine.focusAndExpose(at: CGPoint(x: portraitPt.x, y: portraitPt.y))

        Task {
            await triggerDirectorAnalysis(
                userIntent: nil,
                selectedSubject: selection,
                silentOnMissingKey: false
            )
        }
    }

    internal func clearSubjectAlignmentState() {
        viewModel.isSubjectSelectionMode = false
        viewModel.lockedSubject = nil
        viewModel.lockedSubjectAnchor = nil
        viewModel.detectedSubjectName = nil
        viewModel.detectedSubjectBox = nil
        viewModel.pendingCandidates = []
        motionTracker.setSubjectDriftAnchor(nil)
    }

    internal func cancelInFlightDirectorAnalysis(resetSession: Bool = false) {
        viewModel.analysisGeneration &+= 1
        viewModel.isAnalyzingDirector = false
        viewModel.isSlowNetworkAnalyzing = false
        viewModel.slowNetworkHintTask?.cancel()
        viewModel.slowNetworkHintTask = nil
        motionTracker.notifyBusyAnalyzing(viewModel.verificationTask != nil)
        Task {
            await directorCoordinator.cancelCurrent()
            if resetSession {
                await directorCoordinator.resetSession()
            }
        }
    }

    internal func cancelVerificationAndResetRound() {
        viewModel.verificationGeneration &+= 1
        viewModel.verificationTask?.cancel()
        viewModel.verificationTask = nil
        viewModel.smartZoomVerifyTask?.cancel()
        viewModel.smartZoomVerifyTask = nil
        viewModel.verificationRound = 0
        motionTracker.clearVerificationPending()
        motionTracker.notifyBusyAnalyzing(viewModel.isAnalyzingDirector)
    }

    /// Triggers AI Director framing analysis (called by hands-free `SteadyHoldDetector`, manual `✨ 帮我拍` / voice,
    /// or V2.4 Subject Alignment tap/lasso). Immediately clears prior guidance and displays prominent thinking state
    /// BEFORE off-main-thread GPU capture. Enforces Subject Disambiguation + Ironclad Zero-Fake-Green Invariant!
    internal func triggerDirectorAnalysis(
        userIntent: String?,
        selectedSubject: UserSubjectSelection? = nil,
        silentOnMissingKey: Bool = false
    ) async {
        if !settings.hasConfiguredAIKey {
            if !silentOnMissingKey {
                presentMissingKeyBanner()
            }
            return
        }

        if !silentOnMissingKey && selectedSubject == nil && settings.enableHaptics {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }

        // Clear prior guidance & candidates immediately so cancel/error can NEVER resurrect stale green `拍！`
        viewModel.pendingCandidates = []
        viewModel.activeHiddenFrame = nil
        if !silentOnMissingKey {
            // Manual `✨ 帮我拍` / voice / lasso re-enables Cinema Autopilot for this scene
            viewModel.isLiveCinemaLookDismissedForScene = false
        }
        if selectedSubject == nil,
           let intent = userIntent?.trimmingCharacters(in: .whitespacesAndNewlines),
           !intent.isEmpty {
            // Explicit new voice/text intent replaces any previously locked subject
            viewModel.lockedSubject = nil
            viewModel.lockedSubjectAnchor = nil
            viewModel.detectedSubjectName = nil
            viewModel.detectedSubjectBox = nil
            motionTracker.setSubjectDriftAnchor(nil)
        }
        motionTracker.clearGuidance()
        cancelVerificationAndResetRound()

        viewModel.analysisGeneration &+= 1
        let myGen = viewModel.analysisGeneration
        let myCapSeq = viewModel.captureSequence
        viewModel.isAnalyzingDirector = true
        viewModel.isSlowNetworkAnalyzing = false
        motionTracker.notifyBusyAnalyzing(true)

        viewModel.slowNetworkHintTask?.cancel()
        viewModel.slowNetworkHintTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, viewModel.analysisGeneration == myGen, viewModel.isAnalyzingDirector else { return }
            viewModel.isSlowNetworkAnalyzing = true
        }

        defer {
            if viewModel.analysisGeneration == myGen {
                viewModel.slowNetworkHintTask?.cancel()
                viewModel.slowNetworkHintTask = nil
                viewModel.isSlowNetworkAnalyzing = false
                viewModel.isAnalyzingDirector = false
                motionTracker.notifyBusyAnalyzing(viewModel.verificationTask != nil)
            }
        }

        await settings.syncClient(deepSeekClient)

        let anchorAttitude = motionTracker.snapshotAnchorAttitude()
        let encodedFrame: EncodedImageResult
        do {
            // Paint crisp golden highlight box ONLY when the user just tapped/circled `selectedSubject` on THIS frame!
            encodedFrame = try await cameraEngine.captureCurrentPreviewForAI(
                preset: .viewfinder,
                annotatedSelection: selectedSubject
            )
        } catch {
            if selectedSubject != nil && viewModel.detectedSubjectName == nil {
                clearSubjectAlignmentState()
            }
            if !silentOnMissingKey {
                flashToast(error.localizedDescription)
            }
            return
        }

        guard !Task.isCancelled,
              viewModel.analysisGeneration == myGen,
              viewModel.captureSequence == myCapSeq,
              viewModel.activeCover == nil,
              !hasAnyModalSheet else {
            return
        }

        let telemetrySnapshot = cameraEngine.telemetry
        let capabilitiesSnapshot = cameraEngine.capabilities

        do {
            let decision = try await directorCoordinator.requestAnalysis(
                imageData: encodedFrame.jpegData,
                telemetry: telemetrySnapshot,
                capabilities: capabilitiesSnapshot,
                userIntent: userIntent,
                selectedSubject: selectedSubject
            )
            guard !Task.isCancelled,
                  viewModel.analysisGeneration == myGen,
                  viewModel.captureSequence == myCapSeq,
                  viewModel.activeCover == nil,
                  !hasAnyModalSheet else {
                return
            }

            // Drop stale slow-LTE responses if user already turned > 28° away
            if let anchor = anchorAttitude, motionTracker.angularDriftDegrees(from: anchor) > 28.0 {
                if selectedSubject != nil && viewModel.detectedSubjectName == nil {
                    clearSubjectAlignmentState()
                }
                if !silentOnMissingKey {
                    flashToast("画面已移动，请重新对准")
                }
                return
            }

            viewModel.autoSteadyOfflineBackoffUntil = nil

            // Case 3: Ambiguous cluttered scene -> ask user to pick a subject candidate instead of guessing an arrow!
            // If the user already locked a subject (e.g. post-Smart-Zoom recheck), NEVER bounce back to `.ambiguous`
            // or drop the locked subject!
            if selectedSubject == nil, decision.subjectStatus == .ambiguous {
                motionTracker.clearGuidance()
                viewModel.cinemaWhisperTask?.cancel()
                viewModel.cinemaWhisperText = nil
                if viewModel.lockedSubject == nil, !decision.subjectCandidates.isEmpty {
                    viewModel.detectedSubjectName = nil
                    viewModel.detectedSubjectBox = nil
                    viewModel.pendingCandidates = decision.subjectCandidates
                    motionTracker.setSubjectDriftAnchor(anchorAttitude, thresholdDegrees: 35.0)
                }
                return
            }

            // Clear subject confirmed -> update subject label/box (skipping stale pre-zoom box flash if AI auto-zoomed!)
            viewModel.pendingCandidates = []
            let resolvedName: String? = {
                if let named = decision.detectedSubjectName, !named.isEmpty {
                    return named
                }
                if let explicit = selectedSubject?.name, !explicit.isEmpty {
                    return explicit
                }
                if let lockedName = viewModel.lockedSubject?.name, !lockedName.isEmpty {
                    return lockedName
                }
                return nil
            }()
            let resolvedBox = decision.detectedSubjectBox ?? selectedSubject?.normalizedBox
            viewModel.detectedSubjectName = resolvedName
            if let selected = selectedSubject {
                var updated = selected
                if let resolvedName, !resolvedName.isEmpty {
                    updated.name = resolvedName
                }
                viewModel.lockedSubject = updated
            } else if let resolvedName,
                      let priorName = viewModel.lockedSubject?.name,
                      !priorName.isEmpty,
                      priorName != resolvedName {
                // Scene changed to a different subject without explicit re-selection — release stale lock box
                viewModel.lockedSubject = nil
                viewModel.lockedSubjectAnchor = nil
            }

            let allowZoom = (userIntent != nil && !userIntent!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let isSmartZoom = (decision.guidance?.direction == .zoomIn || decision.guidance?.direction == .zoomOut)
            let currentZoom = telemetrySnapshot.zoomFactor
            let targetAutoZoom = decision.hardware.zoomFactor ?? (isSmartZoom ? decision.guidance?.recommendedZoomFactor : nil)
            let didAutoZoom = (allowZoom || isSmartZoom)
                && (targetAutoZoom != nil && abs((targetAutoZoom ?? currentZoom) - currentZoom) > 0.12)

            if didAutoZoom {
                // Never flash stale pre-zoom coordinates over a newly zoomed frame; wait for post-zoom verify!
                viewModel.detectedSubjectBox = nil
            } else {
                viewModel.detectedSubjectBox = resolvedBox
                if resolvedBox != nil {
                    viewModel.confirmedSubjectFlashToken = UUID()
                }
            }
            if resolvedName != nil || viewModel.lockedSubject != nil {
                motionTracker.setSubjectDriftAnchor(anchorAttitude, thresholdDegrees: 35.0)
            }

            _ = await cameraEngine.apply(
                directorDecision: decision,
                allowZoomOverride: allowZoom,
                isVerificationPass: false
            )

            let hasDirectionalMovementCue: Bool = {
                guard let g = decision.guidance else { return false }
                return !g.isAligned && g.direction != .holdStill
            }()

            // V3.0.1 Live Cinema Autopilot (`一键入戏`) + Optical Intent Whisper
            // Respects manual Film Roll overrides & suppresses whisper while directional guidance card is active!
            viewModel.activeOpticalIntent = decision.hardware.opticalIntent
            if let look = decision.cinemaLook,
               viewModel.isLiveCinemaLookEnabled,
               isUserOnNeutralOrCinemaLook,
               !viewModel.isLiveCinemaLookDismissedForScene {
                let isSameLook = (viewModel.activeCinemaLook == look)
                viewModel.activeCinemaLook = look
                cameraEngine.animateLivePreviewRecipe(
                    to: look.toColorRecipe(),
                    presetID: nil,
                    intensity: 1.0,
                    duration: 0.45
                )
                if hasDirectionalMovementCue || isSmartZoom {
                    viewModel.cinemaWhisperTask?.cancel()
                    viewModel.cinemaWhisperText = nil
                } else if !isSameLook {
                    FuguangHapticsEngine.shared.playCinemaDevelopPulse()
                    let caption = look.moodCaption.isEmpty ? cleanCinemaPillTitle(for: look) : look.moodCaption
                    flashCinemaWhisper(caption)
                }
            } else if hasDirectionalMovementCue {
                viewModel.cinemaWhisperTask?.cancel()
                viewModel.cinemaWhisperText = nil
            }

            // V3.0 Director's Hidden Frame (`寻景魔镜 · 徕卡亮线框`) — suppressed whenever a directional
            // movement arrow/reticle cue is active so brightlines NEVER clash with guidance arrows!
            if let hidden = decision.hiddenFrame,
               !hasDirectionalMovementCue,
               !viewModel.isSubjectSelectionMode,
               viewModel.countdownRemaining == nil {
                viewModel.activeHiddenFrame = hidden
                if resolvedName == nil && viewModel.lockedSubject == nil {
                    motionTracker.setSubjectDriftAnchor(anchorAttitude, thresholdDegrees: 35.0)
                }
            } else {
                viewModel.activeHiddenFrame = nil
            }

            let driftFromAnchor = anchorAttitude.map { motionTracker.angularDriftDegrees(from: $0) } ?? 0.0

            if GuidanceStateMachine.shouldAcceptVerificationPass(decision: decision) {
                // Only accept immediate green lock-in if the phone stayed still (<= 6° drift) since frame capture!
                if driftFromAnchor <= 6.0 {
                    motionTracker.applyGuidance(
                        decision.guidance,
                        anchor: anchorAttitude,
                        zoomFactor: telemetrySnapshot.zoomFactor,
                        reasonShort: decision.reasonShort,
                        requiresVisualVerification: false
                    )
                } else {
                    motionTracker.clearGuidance()
                }
            } else if isSmartZoom, let recZoom = decision.guidance?.recommendedZoomFactor {
                let zoomLabel = abs(recZoom.rounded() - recZoom) < 0.05
                    ? "\(Int(recZoom.rounded()))×"
                    : String(format: "%.1f×", recZoom)
                flashToast("已切至 \(zoomLabel)")
                motionTracker.clearGuidance()
                schedulePostSmartZoomVerification(expectedCaptureSeq: myCapSeq)
            } else {
                // ALWAYS requiresVisualVerification: true for every directional/adjustment cue!
                motionTracker.applyGuidance(
                    decision.guidance,
                    anchor: anchorAttitude,
                    zoomFactor: telemetrySnapshot.zoomFactor,
                    reasonShort: decision.reasonShort,
                    requiresVisualVerification: true
                )
            }
        } catch let dsError as DeepSeekError where dsError == .cancelled {
            // Superseded by newer frame, shutter, or user cancel — ignore cleanly.
        } catch {
            if selectedSubject != nil && viewModel.detectedSubjectName == nil {
                clearSubjectAlignmentState()
            }
            if silentOnMissingKey {
                viewModel.autoSteadyOfflineBackoffUntil = Date().addingTimeInterval(10.0)
            } else {
                flashToast(error.localizedDescription)
            }
        }
    }

    internal func schedulePostSmartZoomVerification(expectedCaptureSeq: UInt64) {
        viewModel.smartZoomVerifyTask?.cancel()
        viewModel.smartZoomVerifyTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard !Task.isCancelled,
                  viewModel.captureSequence == expectedCaptureSeq,
                  viewModel.activeCover == nil,
                  !hasAnyModalSheet,
                  cameraEngine.isSessionRunning,
                  !cameraEngine.isCapturingPhoto,
                  !cameraEngine.isCapturingBurst else {
                return
            }
            await triggerDirectorAnalysis(userIntent: nil, silentOnMissingKey: true)
        }
    }

    /// V2.3 IRONCLAD ZERO-FAKE-GREEN Verify-on-Align Loop:
    /// - NEVER calls `confirmVerificationAligned` on timeout, error, capture failure, or round cap!
    /// - ONLY turns green `拍！` when DeepSeek JUST inspected the fresh frame AND
    ///   `GuidanceStateMachine.shouldAcceptVerificationPass(decision:)` returns `true` (`defects.isEmpty && isAligned == true`).
    internal func triggerVisualVerification() {
        guard settings.hasConfiguredAIKey,
              cameraEngine.isSessionRunning,
              viewModel.activeCover == nil,
              !hasAnyModalSheet,
              !cameraEngine.isCapturingPhoto,
              !cameraEngine.isCapturingBurst else {
            motionTracker.clearGuidance()
            return
        }

        viewModel.verificationTask?.cancel()
        viewModel.verificationGeneration &+= 1
        let myVerifyGen = viewModel.verificationGeneration
        viewModel.verificationRound += 1
        let currentRound = viewModel.verificationRound
        let myCapSeq = viewModel.captureSequence
        motionTracker.notifyBusyAnalyzing(true)

        viewModel.verificationTask = Task { @MainActor in
            defer {
                if viewModel.verificationGeneration == myVerifyGen {
                    viewModel.verificationTask = nil
                    motionTracker.notifyBusyAnalyzing(viewModel.isAnalyzingDirector)
                }
            }

            // 5.0s LTE verification timeout: honestly clears guidance + toast + backoff — NEVER fake green `拍！`!
            let timeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, viewModel.verificationGeneration == myVerifyGen else { return }
                if motionTracker.isAwaitingVerification {
                    viewModel.verificationTask?.cancel()
                    Task { await directorCoordinator.cancelCurrent() }
                    motionTracker.clearGuidance()
                    viewModel.autoSteadyOfflineBackoffUntil = Date().addingTimeInterval(10.0)
                    flashToast("网络较慢，复检未完成")
                }
            }
            defer { timeoutTask.cancel() }

            await settings.syncClient(deepSeekClient)

            let anchorAttitude = motionTracker.snapshotAnchorAttitude()
            let encodedFrame: EncodedImageResult
            do {
                encodedFrame = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
            } catch {
                if !Task.isCancelled, viewModel.verificationGeneration == myVerifyGen {
                    motionTracker.clearGuidance()
                }
                return
            }

            guard !Task.isCancelled,
                  viewModel.verificationGeneration == myVerifyGen,
                  viewModel.captureSequence == myCapSeq,
                  motionTracker.isAwaitingVerification else {
                return
            }

            let telemetrySnapshot = cameraEngine.telemetry
            let capabilitiesSnapshot = cameraEngine.capabilities

            do {
                let decision = try await directorCoordinator.verifyAlignment(
                    imageData: encodedFrame.jpegData,
                    telemetry: telemetrySnapshot,
                    capabilities: capabilitiesSnapshot,
                    verificationRound: currentRound
                )
                guard !Task.isCancelled,
                      viewModel.verificationGeneration == myVerifyGen,
                      viewModel.captureSequence == myCapSeq,
                      motionTracker.isAwaitingVerification else {
                    return
                }

                // IRONCLAD INVARIANT: ONLY place `confirmVerificationAligned` can EVER be called!
                // Also verify the user's hand didn't drift > 6° away while waiting on DeepSeek!
                let verifyDrift = anchorAttitude.map { motionTracker.angularDriftDegrees(from: $0) } ?? 0.0
                if GuidanceStateMachine.shouldAcceptVerificationPass(decision: decision) {
                    if verifyDrift <= 6.0 {
                        motionTracker.confirmVerificationAligned(reasonShort: decision.reasonShort)
                        _ = await cameraEngine.apply(
                            directorDecision: decision,
                            allowZoomOverride: false,
                            isVerificationPass: true
                        )
                    } else {
                        motionTracker.clearGuidance()
                    }
                } else if decision.subjectStatus == .ambiguous {
                    motionTracker.clearGuidance()
                    // Never wipe an explicitly locked subject or pop disambiguation over it during Verify-on-Align!
                    if viewModel.lockedSubject == nil, !decision.subjectCandidates.isEmpty, currentRound < 3 {
                        viewModel.detectedSubjectName = nil
                        viewModel.detectedSubjectBox = nil
                        viewModel.pendingCandidates = decision.subjectCandidates
                        motionTracker.setSubjectDriftAnchor(anchorAttitude, thresholdDegrees: 35.0)
                    }
                } else if currentRound >= 3 {
                    // Honest exit after 3 failed verification rounds — NEVER fake green `拍！`!
                    motionTracker.clearGuidance()
                    flashToast("这个角度不太理想，换个位置试试")
                } else if let nextGuidance = decision.guidance,
                          nextGuidance.direction == .zoomIn || nextGuidance.direction == .zoomOut {
                    // Verification pass does not auto-ramp zoom; show clean tip instead of a stuck magnifying glass!
                    motionTracker.clearGuidance()
                    let zoomTip = nextGuidance.shortLabel.isEmpty ? "可尝试切焦段构图" : nextGuidance.shortLabel
                    flashToast(zoomTip)
                } else if let nextGuidance = decision.guidance {
                    // ALWAYS requiresVisualVerification: true on every adjustment round!
                    viewModel.cinemaWhisperTask?.cancel()
                    viewModel.cinemaWhisperText = nil
                    motionTracker.applyGuidance(
                        nextGuidance,
                        anchor: anchorAttitude,
                        zoomFactor: telemetrySnapshot.zoomFactor,
                        reasonShort: decision.reasonShort,
                        requiresVisualVerification: true
                    )
                    _ = await cameraEngine.apply(
                        directorDecision: decision,
                        allowZoomOverride: false,
                        isVerificationPass: true
                    )
                } else {
                    motionTracker.clearGuidance()
                }
            } catch let dsError as DeepSeekError where dsError == .cancelled {
                // Superseded or cancelled cleanly.
            } catch {
                guard !Task.isCancelled, viewModel.verificationGeneration == myVerifyGen else { return }
                motionTracker.clearGuidance()
                viewModel.autoSteadyOfflineBackoffUntil = Date().addingTimeInterval(10.0)
                flashToast("复检失败，请检查网络")
            }
        }
    }

    internal func startVoiceCommandCapture() {
        viewModel.showVoiceCommandOverlay = true
        Task {
            do {
                try await speechRecognizer.startListening()
            } catch let speechError as SpeechRecognizerError {
                viewModel.showVoiceCommandOverlay = false
                if case .unauthorized = speechError {
                    showMicPermissionAlert = true
                } else {
                    flashToast(speechError.localizedDescription)
                }
            } catch {
                viewModel.showVoiceCommandOverlay = false
                flashToast(error.localizedDescription)
            }
        }
    }

    internal func endVoiceCommandCapture() {
        Task {
            let spoken = await speechRecognizer.stopListening()
            viewModel.showVoiceCommandOverlay = false
            let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                await triggerDirectorAnalysis(userIntent: trimmed)
            }
        }
    }

    internal func cancelVoiceCommandCapture() {
        speechRecognizer.cancelListening()
        viewModel.showVoiceCommandOverlay = false
    }
}
