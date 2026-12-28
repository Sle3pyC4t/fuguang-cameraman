import Foundation

extension DeepSeekClient {
    internal static func applyOffCenterZoomCropGuard(
        decision: inout DirectorDecision,
        telemetry: CameraTelemetry,
        selectedSubject: UserSubjectSelection?
    ) {
        guard decision.subjectStatus == .clear else { return }
        guard let subjectBox = (selectedSubject?.clamped().normalizedBox ?? decision.detectedSubjectBox)?.clamped(),
              subjectBox.w > 0.05, subjectBox.h > 0.05 else {
            return
        }

        let requestedZoom = decision.hardware.zoomFactor
            ?? (decision.guidance?.direction == .zoomIn ? decision.guidance?.recommendedZoomFactor : nil)
        guard let targetZoom = requestedZoom, targetZoom.isFinite else {
            return
        }

        let currentZoom = max(telemetry.zoomFactor, 0.5)
        guard targetZoom > currentZoom * 1.15 else {
            return
        }

        let halfSpan = 0.5 * (currentZoom / targetZoom)
        let minSafe = 0.5 - halfSpan + 0.03
        let maxSafe = 0.5 + halfSpan - 0.03

        let wouldClip = (minSafe >= maxSafe)
            || subjectBox.minX < minSafe
            || subjectBox.maxX > maxSafe
            || subjectBox.minY < minSafe
            || subjectBox.maxY > maxSafe

        guard wouldClip else { return }

        // Suppress unsafe auto-zoom that would chop the user's subject off-screen.
        decision.hardware.zoomFactor = nil
        if decision.guidance?.direction == .zoomIn {
            decision.guidance?.recommendedZoomFactor = nil
        }

        let needsCenteringCue: Bool
        if let g = decision.guidance {
            needsCenteringCue = g.isAligned || g.direction == .holdStill || g.direction == .zoomIn
        } else {
            needsCenteringCue = true
        }

        if needsCenteringCue {
            let dx = subjectBox.midX - 0.5
            let dy = subjectBox.midY - 0.5
            let direction: MoveDirection
            var yawDelta = 0.0
            var pitchDelta = 0.0

            if abs(dx) >= abs(dy) {
                if dx >= 0 {
                    direction = .right
                    yawDelta = min(24.0, max(10.0, abs(dx) * 45.0))
                } else {
                    direction = .left
                    yawDelta = -min(24.0, max(10.0, abs(dx) * 45.0))
                }
            } else {
                if dy < 0 {
                    direction = .tiltUp
                    pitchDelta = min(24.0, max(10.0, abs(dy) * 45.0))
                } else {
                    direction = .tiltDown
                    pitchDelta = -min(24.0, max(10.0, abs(dy) * 45.0))
                }
            }

            let amount: MoveAmount = max(abs(dx), abs(dy)) > 0.20 ? .medium : .small
            let label = direction.defaultShortLabel
            decision.guidance = SpatialGuidance(
                direction: direction,
                amount: amount,
                currentSubjectPoint: subjectBox.center,
                targetPoint: .center,
                pitchDeltaDegrees: pitchDelta,
                rollDeltaDegrees: 0.0,
                yawDeltaDegrees: yawDelta,
                shortLabel: label,
                isAligned: false,
                recommendedZoomFactor: nil
            ).clamped()
            decision.tip = label
            decision.reasonShort = Self.subjectBringIntoFrameReason(subjectName: decision.detectedSubjectName)
            if decision.defects.isEmpty {
                decision.defects = ["主角靠边，拉近会被裁切"]
            }
            decision.compositionScore = min(decision.compositionScore, 72)
        }
    }

    internal static func applySpatialDirectionPhysicsGuard(
        decision: inout DirectorDecision,
        selectedSubject: UserSubjectSelection?
    ) {
        guard decision.subjectStatus == .clear,
              var guidance = decision.guidance,
              !guidance.isAligned else {
            return
        }

        guard let subjectBox = (decision.detectedSubjectBox ?? selectedSubject?.clamped().normalizedBox)?.clamped(),
              subjectBox.w > 0.05, subjectBox.h > 0.05 else {
            return
        }

        // Composition-Respecting Optical Physics Guard:
        // NEVER interfere with healthy off-center Rule-of-Thirds placement (`minX >= 0.12 && maxX <= 0.88`,
        // `minY >= 0.12 && maxY <= 0.88`)! ONLY intervene when the AI's direction is physically suicidal
        // against an ALREADY-CROWDED / CLIPPED frame border (`<= 0.10` or `>= 0.90`).
        let correctedDirection: MoveDirection?
        let rescueReason: String
        let rescueTarget: NormalizedPoint

        switch guidance.direction {
        case .left where subjectBox.maxX >= 0.90:
            // Panning phone LEFT shifts image RIGHT — would chop an already right-clipped subject off-screen!
            correctedDirection = .right
            rescueReason = "右侧快切到了，往回带一点"
            rescueTarget = NormalizedPoint(x: 0.67, y: subjectBox.midY)
        case .right where subjectBox.minX <= 0.10:
            // Panning phone RIGHT shifts image LEFT — would chop an already left-clipped subject off-screen!
            correctedDirection = .left
            rescueReason = "左侧快切到了，往回带一点"
            rescueTarget = NormalizedPoint(x: 0.33, y: subjectBox.midY)
        case .tiltDown where subjectBox.minY <= 0.10,
             .down where subjectBox.minY <= 0.10:
            // Tilting/moving phone DOWN shifts image UP — would chop an already top-clipped subject off-screen!
            correctedDirection = .tiltUp
            rescueReason = "顶部快切到了，往上带一点"
            rescueTarget = NormalizedPoint(x: subjectBox.midX, y: 0.36)
        case .tiltUp where subjectBox.maxY >= 0.90,
             .up where subjectBox.maxY >= 0.90:
            // Tilting/moving phone UP shifts image DOWN — would chop an already bottom-clipped subject off-screen!
            correctedDirection = .tiltDown
            rescueReason = "底部快切到了，往下带一点"
            rescueTarget = NormalizedPoint(x: subjectBox.midX, y: 0.64)
        default:
            correctedDirection = nil
            rescueReason = ""
            rescueTarget = .center
        }

        guard let correctedDirection else {
            return
        }

        guidance.direction = correctedDirection
        guidance.isAligned = false
        guidance.recommendedZoomFactor = nil
        if guidance.amount == .none {
            guidance.amount = .medium
        }
        switch correctedDirection {
        case .right:
            guidance.yawDeltaDegrees = max(10.0, abs(guidance.yawDeltaDegrees))
        case .left:
            guidance.yawDeltaDegrees = -max(10.0, abs(guidance.yawDeltaDegrees))
        case .tiltUp:
            guidance.pitchDeltaDegrees = max(10.0, abs(guidance.pitchDeltaDegrees))
        case .tiltDown:
            guidance.pitchDeltaDegrees = -max(10.0, abs(guidance.pitchDeltaDegrees))
        default:
            break
        }
        guidance.currentSubjectPoint = subjectBox.center
        guidance.targetPoint = rescueTarget
        guidance.shortLabel = correctedDirection.defaultShortLabel

        let clampedGuidance = guidance.clamped()
        decision.guidance = clampedGuidance
        decision.tip = clampedGuidance.shortLabel
        decision.reasonShort = rescueReason
        if decision.defects.isEmpty {
            decision.defects = ["主角边缘快被切到了"]
        }
        decision.compositionScore = min(decision.compositionScore, 72)
    }

    private static func subjectBringIntoFrameReason(subjectName: String?) -> String {
        if let name = subjectName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty,
           !PromptBuilder.containsBannedJargon(name) {
            let quoted = "先把「\(name)」带进画面里"
            if quoted.count <= 12 { return quoted }
            let compact = "先把\(name)带进画面里"
            if compact.count <= 12 { return compact }
        }
        return "先把主角带进画面里"
    }

    internal static func validateAndFormatSmartZoom(
        guidance: inout SpatialGuidance,
        hardware: inout HardwareControlCommand,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile
    ) {
        let currentZoom = telemetry.zoomFactor
        let requestedZoom = guidance.recommendedZoomFactor ?? hardware.zoomFactor

        switch guidance.direction {
        case .zoomIn:
            let higherStops = capabilities.availableZoomFactors.filter { $0 > currentZoom + 0.15 }
            guard !higherStops.isEmpty else {
                // Impossible/no-op zoomIn (e.g. front camera [1.0] or already at max stop) -> convert to `.closer`.
                guidance.direction = .closer
                guidance.recommendedZoomFactor = nil
                hardware.zoomFactor = nil
                guidance.shortLabel = MoveDirection.closer.defaultShortLabel
                return
            }
            let resolvedStop: Double
            if let requestedZoom, requestedZoom > currentZoom + 0.15 {
                resolvedStop = higherStops.min(by: { abs($0 - requestedZoom) < abs($1 - requestedZoom) }) ?? higherStops[0]
            } else {
                resolvedStop = higherStops[0]
            }
            guidance.recommendedZoomFactor = resolvedStop
            hardware.zoomFactor = resolvedStop
            guidance.shortLabel = MoveDirection.zoomIn.formattedShortLabel(recommendedZoomFactor: resolvedStop)

        case .zoomOut:
            let lowerStops = capabilities.availableZoomFactors.filter { $0 < currentZoom - 0.15 }
            guard !lowerStops.isEmpty else {
                // Impossible/no-op zoomOut (e.g. front camera [1.0] or already at widest stop) -> convert to `.back`.
                guidance.direction = .back
                guidance.recommendedZoomFactor = nil
                hardware.zoomFactor = nil
                guidance.shortLabel = MoveDirection.back.defaultShortLabel
                return
            }
            let resolvedStop: Double
            if let requestedZoom, requestedZoom < currentZoom - 0.15 {
                resolvedStop = lowerStops.min(by: { abs($0 - requestedZoom) < abs($1 - requestedZoom) }) ?? lowerStops.last!
            } else {
                resolvedStop = lowerStops.last!
            }
            guidance.recommendedZoomFactor = resolvedStop
            hardware.zoomFactor = resolvedStop
            guidance.shortLabel = MoveDirection.zoomOut.formattedShortLabel(recommendedZoomFactor: resolvedStop)

        default:
            break
        }
    }
}
