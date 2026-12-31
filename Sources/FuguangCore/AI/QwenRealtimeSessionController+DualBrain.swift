import Foundation
import os

// MARK: - V5.2 Handshake Test, Dual-Brain Vision Critic, Auto-Look Baseline & Verbal Safety Nets

extension QwenRealtimeSessionController {

    // MARK: - One-Tap Connection Test (Settings)

    /// Verifies Bailian credentials, workspace domain, and full `session.created -> session.update -> session.updated` handshake.
    public static func testConnection(
        configuration: QwenRealtimeConfiguration,
        apiKey: String,
        timeoutSeconds: Double = 8.0,
        transportFactory: @escaping @Sendable () -> any QwenRealtimeTransport = { URLSessionQwenRealtimeTransport() }
    ) async throws -> String {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw QwenRealtimeError.missingAPIKey }
        let url = try configuration.resolveWebSocketURL()
        let clampedTimeout = min(max(timeoutSeconds, 1.0), 30.0)
        let host = url.host ?? "custom"
        let transport = transportFactory()

        FuguangLog.info("Testing Qwen-Omni realtime connection (\(host), model: \(configuration.model))", category: .network)

        let didTimeout = OSAllocatedUnfairLock(initialState: false)
        do {
            let result = try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask {
                    try await transport.connect(url: url, headers: ["Authorization": "Bearer \(trimmedKey)"])
                    try await Self.awaitNextHandshakeEvent(on: transport, expectUpdated: false)
                    let probe = QwenRealtimeClientEvent.sessionUpdate(
                        instructions: "你是扶光实时摄影师，连接校验中。",
                        voice: configuration.voice,
                        tools: AgentPromptBuilder.realtimeToolDefinitions,
                        modalities: ["text", "audio"],
                        enableSemanticVAD: false,
                        interruptResponse: true
                    )
                    try await transport.send(text: probe)
                    try await Self.awaitNextHandshakeEvent(on: transport, expectUpdated: true)
                    return "已连通通义实时服务（\(configuration.model)）"
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(clampedTimeout * 1_000_000_000))
                    didTimeout.withLock { $0 = true }
                    await transport.close(code: .goingAway, reason: "timeout")
                    throw QwenRealtimeError.connectionTimeout
                }
                guard let first = try await group.next() else { throw QwenRealtimeError.connectionTimeout }
                group.cancelAll()
                return first
            }

            await transport.close(code: .normalClosure, reason: "test_complete")
            FuguangLog.info("Qwen-Omni connection test succeeded (\(host))", category: .network)
            return result
        } catch {
            await transport.close(code: .normalClosure, reason: "test_failed")
            let mapped: QwenRealtimeError
            if didTimeout.withLock({ $0 }) || error is CancellationError { mapped = .connectionTimeout }
            else if let qwenErr = error as? QwenRealtimeError { mapped = qwenErr }
            else { mapped = .transportClosed(reason: error.localizedDescription) }
            FuguangLog.warning("Qwen-Omni connection test failed (\(host))", error: mapped, category: .network)
            throw mapped
        }
    }

    internal static func awaitHandshakeEvent(
        on transport: any QwenRealtimeTransport,
        timeoutSeconds: Double,
        expectUpdated: Bool
    ) async throws {
        let didTimeout = OSAllocatedUnfairLock(initialState: false)
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await Self.awaitNextHandshakeEvent(on: transport, expectUpdated: expectUpdated) }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(max(timeoutSeconds, 0.5) * 1_000_000_000))
                    didTimeout.withLock { $0 = true }
                    await transport.close(code: .goingAway, reason: "timeout")
                    throw QwenRealtimeError.connectionTimeout
                }
                guard let _ = try await group.next() else { throw QwenRealtimeError.connectionTimeout }
                group.cancelAll()
            }
        } catch {
            if didTimeout.withLock({ $0 }) { throw QwenRealtimeError.connectionTimeout }
            throw error
        }
    }

    private static func awaitNextHandshakeEvent(
        on transport: any QwenRealtimeTransport,
        expectUpdated: Bool
    ) async throws {
        while !Task.isCancelled {
            let raw = try await transport.receive()
            switch QwenRealtimeServerEvent.decode(from: raw) {
            case .sessionCreated where !expectUpdated: return
            case .sessionUpdated where expectUpdated: return
            case .error(let code, let message): throw QwenRealtimeError.serverError(code: code, message: message)
            default: continue
            }
        }
        throw CancellationError()
    }

    internal static func displayNameForLUT(_ lutID: String?) -> String? {
        guard let id = lutID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        switch id {
        case "kodak_portra_400": return "柯达暖调"
        case "fuji_classic_chrome": return "富士经典"
        case "ricoh_positive": return "理光街拍"
        case "cinestill_800t": return "电影霓虹"
        case "leica_monochrom": return "高级黑白"
        default: return id.hasPrefix("dna_") ? "专属胶片" : nil
        }
    }

    internal static func formatLookSummary(zoom: Double?, evBias: Double?, lutID: String?) -> String? {
        var parts: [String] = []
        if let zoom, abs(zoom - 1.0) >= 0.15 {
            let zLabel = abs(zoom - zoom.rounded()) < 0.05 ? "\(Int(zoom.rounded()))×" : String(format: "%.1f×", zoom)
            parts.append("\(zLabel) 人像")
        }
        if let lutName = displayNameForLUT(lutID) {
            parts.append(lutName)
        }
        if let evBias, abs(evBias) >= 0.15 {
            parts.append(evBias < 0 ? String(format: "柔压高光 %.1f", evBias) : String(format: "提亮 +%.1f", evBias))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Applies a tasteful commercial film baseline at session start so AI Photographer NEVER outputs flat raw snapshots.
    internal func applyBaselineCommercialLookIfNeeded(telemetry: CameraTelemetry, emitToast: Bool = false) async {
        guard !hasConfiguredLookInSession else { return }
        let needsHighlightGuard = telemetry.highlightClipPct > 3.0 || telemetry.meanLuma > 0.62
        let evBias: Double? = needsHighlightGuard ? -0.25 : nil
        let lutID = "kodak_portra_400"

        _ = try? await bridge.configureCamera(
            zoomFactor: nil,
            evBias: evBias,
            wbKelvin: nil,
            opticalIntent: nil,
            filmLUTID: lutID,
            aspectRatio: nil,
            trackingEnabled: nil,
            framingMode: nil
        )
        hasConfiguredLookInSession = true
        let label = Self.formatLookSummary(zoom: nil, evBias: evBias, lutID: lutID) ?? "柯达暖调"
        snapshot.activeLookLabel = label
        if emitToast {
            snapshot.activeToolToast = "✨ 已调好：\(label)"
        }
        await publishSnapshot()
    }

    /// Deterministically executes a Vision Critic `AutoCameraFix` and updates visible HUD feedback (`VETO-1`, `VETO-6`).
    @discardableResult
    internal func applyAutoCameraFix(_ fix: AutoCameraFix, isFrontCamera: Bool) async -> String? {
        guard !fix.isEmpty else { return nil }
        var appliedParts: [String] = []

        if fix.zoomFactor != nil || fix.evBias != nil || fix.filmLUTID != nil {
            let intent: OpticalIntent? = (fix.zoomFactor ?? 1.0) >= 1.8 ? .bokeh : nil
            _ = try? await bridge.configureCamera(
                zoomFactor: fix.zoomFactor,
                evBias: fix.evBias,
                wbKelvin: nil,
                opticalIntent: intent,
                filmLUTID: fix.filmLUTID,
                aspectRatio: nil,
                trackingEnabled: nil,
                framingMode: nil
            )
            hasConfiguredLookInSession = true
            if let summary = Self.formatLookSummary(zoom: fix.zoomFactor, evBias: fix.evBias, lutID: fix.filmLUTID) {
                appliedParts.append(summary)
                snapshot.activeLookLabel = summary
            }
        }

        if let requestedLight = fix.studioLightMode {
            let effectiveMode: StudioLightMode = (requestedLight == .rearTorch && isFrontCamera) ? .screenRing : requestedLight
            let warmth = fix.studioLightWarmth ?? .warm
            let intensity = effectiveMode == .off ? 0.0 : (fix.studioLightIntensity ?? 0.85)
            let previousMode = snapshot.studioLightMode
            _ = try? await bridge.controlStudioLight(mode: effectiveMode, warmth: warmth, intensity: intensity)
            snapshot.studioLightMode = effectiveMode
            snapshot.studioLightWarmth = warmth
            snapshot.studioLightIntensity = intensity
            if effectiveMode != .off {
                appliedParts.append(effectiveMode == .screenRing ? "暖光补光环" : "柔和眼神灯")
            } else if previousMode != .off {
                appliedParts.append("已关补光")
            }
        }

        guard !appliedParts.isEmpty else { return nil }
        let toast = "✨ 已调好：\(appliedParts.joined(separator: " · "))"
        snapshot.activeToolToast = toast
        await publishSnapshot()
        return appliedParts.joined(separator: "、")
    }

    /// Runs `diagnoseOpeningScene` under a strict wall-clock budget (3.0s) in parallel with WebSocket handshake.
    internal static func runBoundedOpeningDiagnosis(
        critic: any QwenVisionCriticProtocol,
        jpegData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        isFrontCamera: Bool,
        role: ShootingRole,
        policy: EnvironmentPolicy,
        configuration: QwenRealtimeConfiguration,
        apiKey: String,
        budgetSeconds: Double
    ) async -> OpeningSceneDiagnosis? {
        await withTaskGroup(of: OpeningSceneDiagnosis?.self) { group in
            group.addTask {
                await critic.diagnoseOpeningScene(
                    jpegData: jpegData,
                    telemetry: telemetry,
                    capabilities: capabilities,
                    isFrontCamera: isFrontCamera,
                    role: role,
                    policy: policy,
                    configuration: configuration,
                    apiKey: apiKey
                )
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(budgetSeconds, 0.5) * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Applies an opening Vision Critic diagnosis and formats the concise `[旗舰视觉诊断]` prompt block.
    internal func applyOpeningVisionDiagnosis(
        _ diagnosis: OpeningSceneDiagnosis,
        isFrontCamera: Bool
    ) async -> (note: String, emittedToast: Bool) {
        lastCriticIssues = diagnosis.fatalIssues
        let appliedFix = await applyAutoCameraFix(diagnosis.autoCameraFix, isFrontCamera: isFrontCamera)

        var lines: [String] = ["[旗舰视觉诊断 · \(diagnosis.modelUsed)]"]
        if !diagnosis.fatalIssues.isEmpty {
            lines.append("- 画面真实问题：\(diagnosis.fatalIssues.joined(separator: "；"))")
        }
        if let appliedFix {
            lines.append("- 系统已自动调相机：\(appliedFix)")
        }
        if !diagnosis.openingCue.isEmpty {
            lines.append("- 建议开场 1 句指导（<=14字）：「\(diagnosis.openingCue)」")
        }
        lines.append("- 铁律：只说 6–16 字，严禁编造不存在的笑容或光影！")
        return (lines.joined(separator: "\n"), appliedFix != nil)
    }

    /// Deterministic 1-tap instant capture callable from UI hero button (`拍一张`) so tapping NEVER feels dead (`VETO-2`).
    /// Serialized cleanly through `toolBatchTask` / `hasRunningToolBatch` and bypasses per-plan `maxAttempts` cap.
    public func triggerInstantCapture() async {
        guard connectionActive, !isPaused, !isCapturingShutter, !hasRunningToolBatch else { return }
        let gen = generationID
        hasRunningToolBatch = true
        cancelSilentCheckInTimer()
        cancelPlaybackDrainFallback()
        await cancelActiveResponseInternal(flushAudio: true)

        let task = Task { [weak self] in
            guard let self else { return }
            await self.runUserTriggeredInstantCapture(generation: gen)
        }
        toolBatchTask = task
        await task.value
    }

    private func runUserTriggeredInstantCapture(generation gen: UInt64) async {
        defer { if gen == generationID { hasRunningToolBatch = false } }
        guard gen == generationID, connectionActive, !isPaused, !Task.isCancelled else { return }

        let outcome = await executeRealtimeTool(
            name: AgentToolName.captureShot.rawValue,
            rawArguments: #"{"countdown_from":0,"style":"candidMotion","bypass_max_attempts":true}"#
        )
        guard gen == generationID, connectionActive, !isPaused, !Task.isCancelled, let transport else { return }

        do {
            if !outcome.followupJPEGs.isEmpty {
                await ensureAudioSentSinceLastCommit(transport: transport)
                for jpeg in outcome.followupJPEGs.prefix(1) {
                    if let payload = encodeBoundedImageEvent(jpegData: jpeg) {
                        try await transport.send(text: payload)
                        totalVideoFramesSent += 1
                        lastVideoFrameBytes = jpeg.count
                    }
                }
            }
            let note = "[用户点拍一张已抓拍] 工具结果：\(outcome.json)。请根据真实审片结果用 6–16 字极简点评并给下一张升级动作！"
            try await transport.send(text: QwenRealtimeClientEvent.conversationUserTextCreate(text: note))
            if activeResponseID == nil && gen == generationID && !isPaused {
                try await transport.send(text: QwenRealtimeClientEvent.responseCreate())
                armThinkingWatchdog(generation: gen)
            }
        } catch {
            FuguangLog.warning("Qwen-Omni triggerInstantCapture followup failed", error: error, category: .network)
        }
    }

    // MARK: - Verbal `tools: 0` Safety Nets (`VETO-2`, `#424` P0-CAM-1, `#426` P0-RT-2, `#427` P0-ARCH-2)

    private static let futureCoachingRejectors = ["马上", "等会", "一会", "再来", "最后一张", "接下来", "准备"]

    /// Returns `true` if explicit countdown requires playback-drain wait, `false` for 0ms instant candid, or `nil` if not a capture cue.
    internal static func verbalCaptureFallbackMode(for text: String) -> Bool? {
        let countdownCues = ["3、2、1", "3, 2, 1", "3，2，1", "三二一", "三、二、一"]
        if countdownCues.contains(where: { text.contains($0) }) {
            return true
        }
        if futureCoachingRejectors.contains(where: { text.contains($0) }) {
            return nil
        }
        let immediateCues = ["开始抓拍", "抓拍了", "这就拍", "咔嚓", "好，拍了"]
        if immediateCues.contains(where: { text.contains($0) }) {
            return false
        }
        return nil
    }

    internal static func matchesVerbalFinishIntent(_ text: String) -> Bool {
        if futureCoachingRejectors.contains(where: { text.contains($0) }) {
            return false
        }
        let cues = ["精选出来给你", "挑好给你", "挑出来给你", "选好给你", "收工啦", "收工了", "这组拍完啦", "今天就拍到这"]
        return cues.contains { text.contains($0) }
    }

    internal func launchVerbalCaptureFallback(waitForCountdownDrain: Bool, generation gen: UInt64) {
        guard !hasRunningToolBatch, !isCapturingShutter else { return }
        hasRunningToolBatch = true
        cancelSilentCheckInTimer()
        cancelPlaybackDrainFallback()
        FuguangLog.warning("Qwen-Omni verbal capture safety net triggered (tools: 0, waitDrain: \(waitForCountdownDrain))", category: .agent)

        toolBatchTask = Task { [weak self] in
            guard let self else { return }
            await self.runVerbalCaptureFallback(waitForCountdownDrain: waitForCountdownDrain, generation: gen)
        }
    }

    private func runVerbalCaptureFallback(waitForCountdownDrain: Bool, generation gen: UInt64) async {
        defer { if gen == generationID { hasRunningToolBatch = false } }
        guard gen == generationID, !isPaused, connectionActive, !Task.isCancelled else { return }
        if waitForCountdownDrain && isRemoteAudioPlaying {
            let maxWait = min(max(Double(currentResponseAudioBytes) / 48_000.0 + 1.0, 0.4), 10.0)
            await waitForRemotePlaybackDrainIfNeeded(maxSeconds: maxWait, generation: gen)
            guard gen == generationID, !isPaused, connectionActive, !Task.isCancelled, activeResponseID == nil else { return }
        }
        let outcome = await executeRealtimeTool(
            name: AgentToolName.captureShot.rawValue,
            rawArguments: #"{"countdown_from":0,"style":"candidMotion"}"#
        )
        guard gen == generationID, !isPaused, let transport else { return }
        do {
            if !outcome.followupJPEGs.isEmpty {
                await ensureAudioSentSinceLastCommit(transport: transport)
                for jpeg in outcome.followupJPEGs.prefix(1) {
                    if let payload = encodeBoundedImageEvent(jpegData: jpeg) {
                        try await transport.send(text: payload)
                        totalVideoFramesSent += 1
                        lastVideoFrameBytes = jpeg.count
                    }
                }
            }
            let note = "[系统兜底已抓拍] 你刚才口播抓拍但未调工具，系统已自动完成抓拍：\(outcome.json)。请立刻按真实审片简短点评！"
            try await transport.send(text: QwenRealtimeClientEvent.conversationUserTextCreate(text: note))
            if activeResponseID == nil && gen == generationID && !isPaused {
                try await transport.send(text: QwenRealtimeClientEvent.responseCreate())
                armThinkingWatchdog(generation: gen)
            }
        } catch {
            FuguangLog.warning("Qwen-Omni verbal capture fallback send failed", error: error, category: .network)
        }
    }

    internal func launchVerbalFinishFallback(summary: String, generation gen: UInt64) {
        guard !hasRunningToolBatch, !snapshot.capturedShots.isEmpty else { return }
        hasRunningToolBatch = true
        cancelSilentCheckInTimer()
        cancelPlaybackDrainFallback()
        FuguangLog.warning("Qwen-Omni verbal finish_shoot safety net triggered (tools: 0)", category: .agent)

        toolBatchTask = Task { [weak self] in
            guard let self else { return }
            await self.runVerbalFinishFallback(summary: summary, generation: gen)
        }
    }

    private func runVerbalFinishFallback(summary: String, generation gen: UInt64) async {
        defer { if gen == generationID { hasRunningToolBatch = false } }
        guard gen == generationID, !isPaused, !Task.isCancelled else { return }
        if isRemoteAudioPlaying {
            let maxWait = min(max(Double(currentResponseAudioBytes) / 48_000.0 + 1.0, 0.4), 10.0)
            await waitForRemotePlaybackDrainIfNeeded(maxSeconds: maxWait, generation: gen)
        }
        guard gen == generationID, !isPaused, !Task.isCancelled else { return }
        let args = AgentJSONValue.object([
            "summary_speech": .string(summary),
            "top_shot_ids": .array(snapshot.passedShots.map { .string($0.shotID) })
        ]).compactJSONString()
        _ = await executeRealtimeTool(name: AgentToolName.finishShoot.rawValue, rawArguments: args)
        generationID &+= 1
        await teardownCurrentTransport(notifyDisconnected: true)
    }
}
