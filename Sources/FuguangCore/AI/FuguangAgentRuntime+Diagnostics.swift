import Foundation

// MARK: - V6.1c/V6.3 Full-Fidelity Tool Diagnostics & Dynamic Tool Filtering (`#499`, `#526`)

extension FuguangAgentRuntime {
    /// Dynamically filters available tool definitions per turn (`#526`):
    /// - Excludes `mark_shot_verdict` when no un-verdicted captured shot exists (eliminating 6-turn spin loops).
    /// - Excludes `move_camera` and `scan_environment` in stationary `soloPropped` mode.
    internal func activeToolsForCurrentState() -> [AgentToolDefinition] {
        let hasPendingVerdict = snapshot.capturedShots.contains { $0.verdictPassed == nil }
        let isPropped = snapshot.shootingRole == .soloPropped || snapshot.actuatorMode.isStationaryProp
        return AgentPromptBuilder.allToolDefinitions.filter { def in
            guard let tool = AgentToolName(rawValue: def.name) else { return true }
            if tool == .markShotVerdict && !hasPendingVerdict { return false }
            if isPropped && (tool == .moveCamera || tool == .scanEnvironment) { return false }
            return true
        }
    }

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

    /// Syncs persisted Apple Photos `phAssetLocalID`s and edited Quick Film Look recipes back into the runtime snapshot.
    public func markShotsSaved(
        savedIDs: [String: String],
        updatedRecipes: [String: ColorRecipe] = [:]
    ) async {
        var didChange = false
        for idx in snapshot.capturedShots.indices {
            let sid = snapshot.capturedShots[idx].shotID
            if let assetID = savedIDs[sid], !assetID.isEmpty {
                snapshot.capturedShots[idx].phAssetLocalID = assetID
                didChange = true
            }
            if let recipe = updatedRecipes[sid] {
                snapshot.capturedShots[idx].recipe = recipe
                didChange = true
            }
        }
        if didChange {
            await publishSnapshot()
        }
    }

    /// Refreshes lens/hardware context after the user flips front/rear camera mid-session and feeds a fresh ~25KB frame.
    public func notifyCameraContextChanged() async {
        await refreshContextIntoSnapshot()
        await publishSnapshot()
        guard !messages.isEmpty, !isPaused, !isCapturingShutter else { return }

        let startGen = generationID
        let ctx = await bridge.currentShootingContext()
        let (_, capabilities) = await bridge.currentTelemetryAndCapabilities()
        let stops = capabilities.availableZoomFactors.map { z in
            abs(z - z.rounded()) < 0.05 ? "\(Int(z.rounded()))x" : String(format: "%.1fx", z)
        }.joined(separator: "/")
        let lensDesc = ctx.isRearCamera ? "后置主摄" : "前置镜头"

        var parts: [DeepSeekContentPart] = []
        if let obs = try? await bridge.observeScene(highRes: false), !obs.jpegData.isEmpty {
            let (part, kb) = makeAgentFastImagePart(obs.jpegData)
            FuguangLog.info("Camera flipped to \(lensDesc) (stops: \(stops), frame: \(kb)KB)", category: .agent)
            parts = [part]
        }

        guard !messages.isEmpty, !isPaused, !isCapturingShutter, generationID == startGen else { return }
        let flipGen = await cancelActiveRun(interruptHardware: true)
        guard !isPaused, generationID == flipGen else { return }
        sealOrphanToolCalls(status: "camera_context_changed")
        await appendBatchedVisualObservation(
            parts: parts,
            summaries: ["切换为\(lensDesc)（可用变焦：\(stops)）"]
        )
        nextStepNeedsThinking = false
        launchLoop()
    }

    /// Passthrough already-compact bridge JPEGs (`<= 45KB`) to avoid double-encoding; compresses larger frames to `448px/0.55`.
    internal func makeAgentFastImagePart(_ rawData: Data) -> (part: DeepSeekContentPart, sizeKB: Int) {
        if rawData.count <= 45_000,
           let passthrough = try? ImageEncoder.encodeOrPassthroughJPEG(imageData: rawData, preset: .agentFast) {
            return (.imageURL(DeepSeekImageURL(url: passthrough.dataURI, detail: .low)), max(1, passthrough.jpegData.count / 1024))
        }
        if let fast = try? ImageEncoder.encode(imageData: rawData, preset: .agentFast) {
            return (.imageURL(DeepSeekImageURL(url: fast.dataURI, detail: .low)), max(1, fast.jpegData.count / 1024))
        }
        return (.imageURL(DeepSeekImageURL(url: "data:image/jpeg;base64,\(rawData.base64EncodedString())", detail: .low)), max(1, rawData.count / 1024))
    }
}
