import Foundation

// MARK: - V6.1c Full-Fidelity Human-Readable Tool & Turn Diagnostics (`#499`)

extension FuguangAgentRuntime {
    internal static func shortShotID(_ id: String) -> String {
        String(id.prefix(8))
    }

    internal static func previewText(_ raw: String?, limit: Int = 80) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        return String(trimmed.prefix(limit))
    }

    internal static func logConfigureCamera(
        zoom: Double?, ev: Double?, lut: String?, wb: Double?, aspect: String?
    ) {
        var parts: [String] = []
        if let zoom { parts.append(String(format: "zoom=%.1fx", zoom)) }
        if let ev { parts.append(String(format: "ev=%.2f", ev)) }
        if let lut { parts.append("lut=\(lut.isEmpty ? "original" : lut)") }
        if let wb { parts.append("wb=\(Int(wb.rounded()))K") }
        if let aspect { parts.append("aspect=\(aspect)") }
        FuguangLog.info("Tool configure_camera(\(parts.isEmpty ? "none" : parts.joined(separator: " ")))", category: .agent)
    }

    internal static func logControlStudioLight(mode: StudioLightMode, warmth: StudioLightWarmth, intensity: Double) {
        FuguangLog.info(
            "Tool control_studio_light(mode=\(mode.rawValue) warmth=\(warmth.rawValue) intensity=\(String(format: "%.2f", intensity)))",
            category: .agent
        )
    }

    internal static func logSpeakAndDirectStart(speech: String, waitForReady: Bool, maxWait: Double) {
        FuguangLog.info(
            "Tool speak_and_direct(speech=\"\(previewText(speech))\" wait=\(waitForReady) max=\(String(format: "%.1fs", maxWait)))",
            category: .agent
        )
    }

    internal static func logSpeakAndDirectResult(
        waitForReady: Bool,
        result: AgentSpeakResult,
        frameKB: Int?,
        antiLoopWarned: Bool
    ) {
        let reason = result.triggerReason ?? (result.interrupted ? "interrupted" : "spoken")
        let heard = previewText(result.heardReply, limit: 60)
        let kbNote = frameKB.map { " frame=\($0)KB" } ?? ""
        let warnNote = antiLoopWarned ? " [anti_loop_warning]" : ""
        if waitForReady || !heard.isEmpty || antiLoopWarned {
            FuguangLog.info(
                "Tool speak_and_direct result(reason=\(reason) timedOut=\(result.timedOut) heard=\"\(heard)\"\(kbNote))\(warnNote)",
                category: .agent
            )
        }
    }

    internal static func logCaptureShot(
        style: AgentCaptureStyle,
        countdown: Int,
        preSpeech: String?,
        shotID: String,
        sizeKB: Int
    ) {
        FuguangLog.info(
            "Tool capture_shot(style=\(style.rawValue) countdown=\(countdown) pre=\"\(previewText(preSpeech, limit: 40))\") -> shot=\(shortShotID(shotID)) (\(sizeKB)KB)",
            category: .agent
        )
    }

    internal static func logMarkShotVerdict(
        shotID: String,
        passed: Bool,
        score: Int?,
        issues: [String],
        spokenFeedback: String
    ) {
        let scoreStr = score.map(String.init) ?? "-"
        let issuesStr = issues.joined(separator: ",")
        FuguangLog.info(
            "Tool mark_shot_verdict(shot=\(shortShotID(shotID)) passed=\(passed) score=\(scoreStr) issues=[\(issuesStr)] spoken=\"\(previewText(spokenFeedback))\")",
            category: .agent
        )
    }

    internal static func logMoveCamera(yaw: Double, pitch: Double, speech: String?) {
        FuguangLog.info(
            "Tool move_camera(yaw=\(String(format: "%.1f", yaw)) pitch=\(String(format: "%.1f", pitch)) speech=\"\(previewText(speech, limit: 40))\")",
            category: .agent
        )
    }

    internal static func logScanEnvironment(keyframes: Int, speech: String?) {
        FuguangLog.info(
            "Tool scan_environment(keyframes=\(keyframes) speech=\"\(previewText(speech, limit: 40))\")",
            category: .agent
        )
    }

    internal static func logUpdateShootPlan(goal: String, shotCount: Int) {
        FuguangLog.info(
            "Tool update_shoot_plan(shots=\(shotCount) goal=\"\(previewText(goal, limit: 40))\")",
            category: .agent
        )
    }

    internal static func logFinishShoot(topCount: Int, summary: String) {
        FuguangLog.info(
            "Tool finish_shoot(top=\(topCount) summary=\"\(previewText(summary))\")",
            category: .agent
        )
    }

    internal static func formatLookSummary(zoom: Double?, evBias: Double?, lutID: String?) -> String? {
        var parts: [String] = []
        if let zoom, abs(zoom - 1.0) >= 0.15 {
            let zLabel = abs(zoom - zoom.rounded()) < 0.05 ? "\(Int(zoom.rounded()))×" : String(format: "%.1f×", zoom)
            parts.append("\(zLabel) 人像")
        }
        if let lutID, !lutID.isEmpty {
            let lutName: String? = switch lutID {
            case "kodak_portra_400": "柯达暖调"
            case "fuji_classic_chrome": "富士经典"
            case "ricoh_positive": "理光街拍"
            case "cinestill_800t": "电影霓虹"
            case "leica_monochrom": "高级黑白"
            default: lutID.hasPrefix("dna_") ? "专属胶片" : nil
            }
            if let lutName { parts.append(lutName) }
        }
        if let evBias, abs(evBias) >= 0.15 {
            parts.append(evBias < 0 ? String(format: "柔压高光 %.1f", evBias) : String(format: "提亮 +%.1f", evBias))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
