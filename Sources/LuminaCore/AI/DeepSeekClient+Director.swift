import Foundation

extension DeepSeekClient {
    // MARK: - Protocol A: Viewfinder Director

    public func analyzeViewfinder(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String? = nil,
        sessionContext: DirectorSessionSnapshot? = nil,
        isVerificationPass: Bool = false,
        selectedSubject: UserSubjectSelection? = nil
    ) async throws -> DirectorDecision {
        try checkCancellation()

        let encoded = try encodeImage(imageData, preset: .viewfinder, allowJPEGPassthrough: true)
        let messages = PromptBuilder.buildDirectorMessages(
            encodedImage: encoded,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent,
            sessionContext: sessionContext,
            isVerificationPass: isVerificationPass,
            selectedSubject: selectedSubject
        )

        // CRITICAL: DeepSeek V4.1 Flash has thinking enabled by default;
        // real-time viewfinder MUST explicitly disable thinking for sub-second latency.
        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: messages,
            thinking: .disabled,
            temperature: 0.1,
            maxTokens: 650,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.directorTimeout
        )
        let decoded: DirectorDecision = try decodeSanitizedJSON(DirectorDecision.self, from: rawContent)
        return normalizeDirectorDecision(
            decoded,
            telemetry: telemetry,
            capabilities: capabilities,
            selectedSubject: selectedSubject,
            sessionContext: sessionContext,
            isVerificationPass: isVerificationPass
        )
    }

    private func normalizeDirectorDecision(
        _ rawDecision: DirectorDecision,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        selectedSubject: UserSubjectSelection? = nil,
        sessionContext: DirectorSessionSnapshot? = nil,
        isVerificationPass: Bool = false
    ) -> DirectorDecision {
        var decision = rawDecision.clamped()
        let trackedSubjectName = Self.sanitizeSubjectLabel(
            sessionContext?.recentTurns.reversed().compactMap(\.subjectName).first,
            maxChars: 6
        )

        // 1. Sanitize `detectedSubjectName`, `subjectCandidates`, `cinemaLook`, and `hiddenFrame`.
        decision.detectedSubjectName = Self.sanitizeSubjectLabel(decision.detectedSubjectName, maxChars: 6)
        decision.subjectCandidates = Array(
            decision.subjectCandidates.compactMap { candidate -> SubjectCandidate? in
                guard let cleanName = Self.sanitizeSubjectLabel(candidate.name, maxChars: 6) else {
                    return nil
                }
                let cleanHint = Self.sanitizeSubjectHint(candidate.hint, maxChars: 12)
                return SubjectCandidate(
                    id: candidate.id,
                    name: cleanName,
                    box: candidate.box.clamped(),
                    hint: cleanHint
                )
            }.prefix(3)
        )
        if let rawLook = decision.cinemaLook {
            decision.cinemaLook = Self.normalizeCinemaLook(rawLook)
        }
        if isVerificationPass {
            decision.hiddenFrame = nil
        } else if let rawHidden = decision.hiddenFrame {
            decision.hiddenFrame = Self.normalizeHiddenFrame(
                rawHidden,
                telemetry: telemetry,
                capabilities: capabilities
            )
        }

        // 2. Enforce V2.4 Subject Alignment invariants:
        if let selection = selectedSubject?.clamped() {
            // Case A: User explicitly tapped/circled a target -> strictly `.clear`, zero candidates.
            decision.subjectStatus = .clear
            decision.subjectCandidates = []
            if decision.detectedSubjectBox == nil {
                decision.detectedSubjectBox = selection.normalizedBox
            }
            if decision.detectedSubjectName == nil {
                decision.detectedSubjectName = Self.sanitizeSubjectLabel(selection.name, maxChars: 6) ?? "选中主角"
            }
            if decision.hardware.focusPoint == nil {
                decision.hardware.focusPoint = selection.normalizedPoint
            }
        } else if isVerificationPass {
            // Case A2: Verify-on-Align pass — preserve locked/tracked subject continuity and NEVER
            // bounce back into `.ambiguous` chooser (while strictly blocking fake green if model
            // accidentally returned `.ambiguous`!).
            let bouncedAmbiguous = (decision.subjectStatus == .ambiguous)
            decision.subjectStatus = .clear
            decision.subjectCandidates = []
            if decision.detectedSubjectName == nil {
                decision.detectedSubjectName = trackedSubjectName
            }
            if bouncedAmbiguous {
                decision.compositionScore = min(decision.compositionScore, 60)
                decision.guidance = nil
                decision.tip = ""
                decision.hardware.zoomFactor = nil
                if decision.defects.isEmpty {
                    decision.defects = ["画面主角不明确"]
                }
                return decision
            }
        } else if decision.subjectStatus == .ambiguous {
            if !decision.subjectCandidates.isEmpty {
                // Case B: Cluttered/ambiguous scene with valid candidates -> NO arrows, NO zoom jump, NO hiddenFrame, score <= 60.
                decision.detectedSubjectName = nil
                decision.detectedSubjectBox = nil
                decision.guidance = nil
                decision.hiddenFrame = nil
                decision.tip = ""
                decision.compositionScore = min(decision.compositionScore, 60)
                decision.hardware.zoomFactor = nil
                if let rawReason = decision.reasonShort?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawReason.isEmpty,
                   !PromptBuilder.containsBannedJargon(rawReason),
                   !Self.isSycophanticReason(rawReason) {
                    decision.reasonShort = rawReason.count > 12 ? String(rawReason.prefix(12)) : rawReason
                } else {
                    decision.reasonShort = "请点选你想拍的主角"
                }
                return decision
            } else {
                // Case C: Ambiguous with empty/stripped candidates -> fall back to `.clear` so UI
                // never displays an empty chooser, AND strictly cap score + clear guidance so an
                // AI-declared `.ambiguous` frame can NEVER become fake green "拍！"!
                decision.subjectStatus = .clear
                decision.subjectCandidates = []
                decision.detectedSubjectName = nil
                decision.detectedSubjectBox = nil
                decision.hiddenFrame = nil
                decision.compositionScore = min(decision.compositionScore, 60)
                decision.guidance = nil
                decision.tip = ""
                decision.hardware.zoomFactor = nil
                return decision
            }
        } else {
            // `.clear` status must not carry stale disambiguation candidates; preserve tracked
            // subject name on same-scene continuous follow-up (e.g. post-Smart-Zoom) if omitted.
            decision.subjectCandidates = []
            if decision.detectedSubjectName == nil,
               let trackedSubjectName,
               let lastTurn = sessionContext?.recentTurns.last,
               lastTurn.sceneType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                == decision.sceneType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                decision.detectedSubjectName = trackedSubjectName
            }
        }

        let hasDefects = !decision.defects.isEmpty

        // Sanitize `reasonShort`: strip banned photography jargon, replace sycophantic reasons when
        // defects remain, and cap at 12 Chinese chars.
        if let rawReason = decision.reasonShort?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawReason.isEmpty {
            if PromptBuilder.containsBannedJargon(rawReason) {
                decision.reasonShort = nil
            } else if hasDefects && Self.isSycophanticReason(rawReason) {
                decision.reasonShort = Self.firstCleanDefectSnippet(from: decision.defects, maxChars: 10)
            } else if rawReason.count > 12 {
                decision.reasonShort = String(rawReason.prefix(12))
            } else {
                decision.reasonShort = rawReason
            }
        } else {
            decision.reasonShort = nil
        }

        if hasDefects {
            // V2.2 Anti-Sycophant Hard Guard: flawed frames MUST be capped <= 79 and NEVER aligned.
            decision.compositionScore = min(decision.compositionScore, 79)
        }

        // If active defects remain and AI omitted `guidance` completely, synthesize a sensible
        // defect-derived fallback guidance so the HUD never silently drops guidance.
        if hasDefects && decision.guidance == nil {
            let fallbackDirection = Self.inferFallbackDirection(from: decision.defects)
            decision.guidance = SpatialGuidance(
                direction: fallbackDirection,
                amount: .small,
                shortLabel: fallbackDirection.defaultShortLabel,
                isAligned: false
            )
            if decision.reasonShort == nil {
                decision.reasonShort = Self.firstCleanDefectSnippet(from: decision.defects, maxChars: 10)
            }
        }

        if var guidance = decision.guidance {
            // Validate `.zoomIn` / `.zoomOut` against current `telemetry.zoomFactor` & `capabilities.availableZoomFactors`.
            if guidance.direction == .zoomIn || guidance.direction == .zoomOut {
                Self.validateAndFormatSmartZoom(
                    guidance: &guidance,
                    hardware: &decision.hardware,
                    telemetry: telemetry,
                    capabilities: capabilities
                )
            }

            if hasDefects {
                // NEVER allow aligned / "完美" when concrete visual defects remain!
                guidance.isAligned = false
                if guidance.direction == .holdStill {
                    let fallbackDirection = Self.inferFallbackDirection(from: decision.defects)
                    guidance.direction = fallbackDirection
                    guidance.recommendedZoomFactor = nil
                    if guidance.amount == .none {
                        guidance.amount = .small
                    }
                    guidance.shortLabel = fallbackDirection.defaultShortLabel
                } else if guidance.direction == .zoomIn || guidance.direction == .zoomOut {
                    guidance.shortLabel = guidance.direction.formattedShortLabel(
                        recommendedZoomFactor: guidance.recommendedZoomFactor
                    )
                } else {
                    let label = guidance.shortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    if label.isEmpty
                        || label.count > 6
                        || label == MoveDirection.holdStill.defaultShortLabel
                        || PromptBuilder.containsBannedJargon(label) {
                        guidance.shortLabel = guidance.direction.defaultShortLabel
                    }
                }
            } else if decision.compositionScore >= 88
                || ((guidance.direction == .holdStill || guidance.isAligned) && decision.compositionScore >= 82) {
                guidance.direction = .holdStill
                guidance.amount = .none
                guidance.isAligned = true
                guidance.recommendedZoomFactor = nil
                guidance.shortLabel = MoveDirection.holdStill.defaultShortLabel
            } else {
                // Score < 88 with non-aligned cue (or contradictory low-score < 82 "holdStill/isAligned"):
                // NEVER fake green!
                guidance.isAligned = false
                if guidance.direction == .holdStill {
                    guidance.direction = .closer
                    if guidance.amount == .none {
                        guidance.amount = .small
                    }
                    guidance.shortLabel = MoveDirection.closer.defaultShortLabel
                } else if guidance.direction == .zoomIn || guidance.direction == .zoomOut {
                    guidance.shortLabel = guidance.direction.formattedShortLabel(
                        recommendedZoomFactor: guidance.recommendedZoomFactor
                    )
                } else {
                    let label = guidance.shortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    if label.isEmpty
                        || label.count > 6
                        || label == MoveDirection.holdStill.defaultShortLabel
                        || PromptBuilder.containsBannedJargon(label) {
                        guidance.shortLabel = guidance.direction.defaultShortLabel
                    }
                }
            }

            let clampedGuidance = guidance.clamped()
            decision.guidance = clampedGuidance
            decision.tip = clampedGuidance.shortLabel
        } else if !hasDefects && decision.compositionScore >= 88 {
            decision.guidance = .aligned
            decision.tip = MoveDirection.holdStill.defaultShortLabel
        } else if PromptBuilder.containsBannedJargon(decision.tip) {
            decision.tip = ""
        }

        // 4. V3.0.1 Off-Center Zoom-Crop Safety Guard (runs AFTER `validateAndFormatSmartZoom` so
        // it inspects the FINAL snapped optical `targetZoom`, closing both nil-zoom auto-fill and
        // 1.5x -> 2.0x snap bypasses!).
        Self.applyOffCenterZoomCropGuard(
            decision: &decision,
            telemetry: telemetry,
            selectedSubject: selectedSubject
        )

        // 5. V3.0.1 Deterministic Camera-vs-Subject Spatial Sign Physics Safety Guard:
        // NEVER trust the VLM alone on camera-vs-subject direction sign! If a cue would push
        // an already-crowded/clipped subject further OFF the nearest screen border, deterministically
        // flip the suicidal direction (while keeping healthy off-center thirds 100% untouched).
        Self.applySpatialDirectionPhysicsGuard(
            decision: &decision,
            selectedSubject: selectedSubject
        )

        return decision
    }

    private static func inferFallbackDirection(from defects: [String]) -> MoveDirection {
        let combined = defects.joined(separator: " ").lowercased()
        if combined.contains("歪") || combined.contains("斜") || combined.contains("倾")
            || combined.contains("tilt") || combined.contains("crooked") {
            return .levelRight
        }
        if combined.contains("窗") || combined.contains("边缘") || combined.contains("遮挡")
            || combined.contains("太远") || combined.contains("太小")
            || combined.contains("window") || combined.contains("edge") {
            return .closer
        }
        if combined.contains("太近") || combined.contains("太挤") || combined.contains("裁")
            || combined.contains("切掉") || combined.contains("cramped") {
            return .back
        }
        if combined.contains("暗") || combined.contains("乱") || combined.contains("背光")
            || combined.contains("dark") || combined.contains("clutter") {
            return .right
        }
        return .right
    }

    private static func isSycophanticReason(_ reason: String) -> Bool {
        let lower = reason.lowercased()
        let sycophanticTerms = ["干净了", "完美", "正好拍", "可以拍", "已避开", "很棒", "很好", "perfect", "aligned"]
        return sycophanticTerms.contains { lower.contains($0) }
    }

    private static func firstCleanDefectSnippet(from defects: [String], maxChars: Int) -> String? {
        for defect in defects {
            let trimmed = defect.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !PromptBuilder.containsBannedJargon(trimmed) {
                return trimmed.count > maxChars ? String(trimmed.prefix(maxChars)) : trimmed
            }
        }
        return nil
    }

    private static func sanitizeSubjectLabel(_ raw: String?, maxChars: Int) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !PromptBuilder.containsBannedJargon(trimmed) else {
            return nil
        }
        return trimmed.count > maxChars ? String(trimmed.prefix(maxChars)) : trimmed
    }

    private static func sanitizeSubjectHint(_ raw: String, maxChars: Int) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !PromptBuilder.containsBannedJargon(trimmed) else {
            return ""
        }
        return trimmed.count > maxChars ? String(trimmed.prefix(maxChars)) : trimmed
    }

    private static func normalizeCinemaLook(_ raw: CinemaLookDirective) -> CinemaLookDirective {
        var look = raw.clamped()
        look.lutID = sanitizeLUTID(look.lutID) ?? ""
        let trimmedCaption = look.moodCaption.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedCaption.isEmpty || PromptBuilder.containsBannedJargon(trimmedCaption) {
            look.moodCaption = Self.defaultCaption(forLUTID: look.lutID)
        } else {
            look.moodCaption = String(trimmedCaption.prefix(16))
        }
        return look.clamped()
    }

    private static func defaultCaption(forLUTID lutID: String) -> String {
        switch lutID {
        case "cinestill_800t": return "夜色青橙 · 霓虹微晕"
        case "kodak_portra_400": return "柔暖日光 · 胶片质感"
        case "fuji_classic_chrome": return "纪实胶片 · 层次干净"
        case "ricoh_positive": return "浓郁街头 · 色彩利落"
        case "leica_monochrom": return "银盐黑白 · 纯粹明暗"
        default: return "电影光影 · 实时入戏"
        }
    }

    private static func normalizeHiddenFrame(
        _ raw: HiddenFrameSuggestion,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile
    ) -> HiddenFrameSuggestion? {
        guard var valid = raw.clamped(availableZoomFactors: capabilities.availableZoomFactors) else {
            return nil
        }

        // Reject no-op hidden frames that neither tighten zoom nor offer a distinct cinema/print aspect ratio.
        let changesZoom = abs(valid.recommendedZoom - telemetry.zoomFactor) > 0.15
        let changesAspect = valid.recommendedAspect != .original
        guard changesZoom || changesAspect else {
            return nil
        }

        let trimmedTag = valid.tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTag.isEmpty || PromptBuilder.containsBannedJargon(trimmedTag) {
            let zoomInt = valid.recommendedZoom.rounded()
            let zoomText = abs(valid.recommendedZoom - zoomInt) < 0.05
                ? "\(Int(zoomInt))"
                : String(format: "%.1f", valid.recommendedZoom)
            valid.tag = changesZoom ? "\(zoomText)× 电影感" : "\(valid.recommendedAspect.rawValue) 电影感"
        } else {
            valid.tag = String(trimmedTag.prefix(12))
        }

        let trimmedReason = valid.reasonShort.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedReason.isEmpty || PromptBuilder.containsBannedJargon(trimmedReason) {
            valid.reasonShort = "隐藏大片视角"
        } else {
            valid.reasonShort = String(trimmedReason.prefix(14))
        }
        return valid
    }
}
