import Foundation

// MARK: - 10-Tool Execution Handlers for `FuguangAgentRuntime`

extension FuguangAgentRuntime {
    internal func executeTool(_ call: AgentWireToolCall, generation gen: UInt64) async -> ToolOutcome {
        let args = call.parsedArguments
        guard let tool = AgentToolName(tolerant: call.name) else {
            return ToolOutcome(json: compactJSON(["ok": false, "error": .string("未知工具：\(call.name)")]))
        }

        let sig = call.canonicalSignature
        let neededPrior = config.maxConsecutiveDuplicateTools - 1
        if recentSignatures.count >= neededPrior && recentSignatures.suffix(neededPrior).allSatisfy({ $0 == sig }) {
            recentSignatures.removeAll()
            FuguangLog.warning("Agent blocked duplicate tool loop: \(tool.rawValue)", category: .agent)
            return ToolOutcome(json: compactJSON([
                "ok": false, "blocked": true,
                "reason": .string("连续 \(config.maxConsecutiveDuplicateTools) 次重复调用相同参数，请立即换策略、推进下一步或收工。")
            ]))
        }
        recentSignatures.append(sig)
        if recentSignatures.count > config.maxConsecutiveDuplicateTools * 2 {
            recentSignatures.removeFirst()
        }
        snapshot.lastToolSummary = tool.displayLabel
        FuguangLog.debug("Agent tool dispatch: \(tool.rawValue)", category: .agent)

        do {
            switch tool {
            case .observeScene: return try await runObserveScene(callID: call.id, args: args)
            case .scanEnvironment: return try await runScanEnvironment(callID: call.id, args: args)
            case .moveCamera: return try await runMoveCamera(callID: call.id, args: args)
            case .configureCamera: return try await runConfigureCamera(args: args)
            case .controlStudioLight: return try await runControlStudioLight(args: args)
            case .updateShootPlan: return await runUpdateShootPlan(args: args)
            case .speakAndDirect: return try await runSpeakAndDirect(callID: call.id, args: args, generation: gen)
            case .captureShot: return try await runCaptureShot(callID: call.id, args: args)
            case .markShotVerdict: return await runMarkShotVerdict(args: args)
            case .finishShoot: return await runFinishShoot(args: args, generation: gen)
            }
        } catch is CancellationError {
            return ToolOutcome(json: compactJSON(["ok": false, "status": "cancelled_by_user"]))
        } catch {
            FuguangLog.warning("Agent tool \(tool.rawValue) failed", error: error, category: .agent)
            return ToolOutcome(json: compactJSON(["ok": false, "error": .string(error.localizedDescription)]))
        }
    }

    private func runObserveScene(callID: String, args: AgentJSONValue) async throws -> ToolOutcome {
        let highRes = args["high_res"]?.boolValue ?? false
        snapshot.phase = .scanning
        await publishSnapshot()

        let (jpeg, telemetry, actuator) = try await bridge.observeScene(highRes: highRes)
        snapshot.actuatorMode = actuator
        await publishSnapshot()

        let part = makeImagePart(jpeg, preset: highRes ? .darkroom : .viewfinder, detailOverride: highRes ? .high : .low)
        let label = highRes ? "高清观察" : "实时画面"
        return ToolOutcome(
            json: compactJSON([
                "ok": true, "high_res": .bool(highRes), "zoom_factor": .number(telemetry.zoomFactor),
                "mean_luma": .number(Double(telemetry.meanLuma)),
                "highlight_clip_pct": .number(Double(telemetry.highlightClipPct)),
                "image_attached_next": true
            ]),
            visualParts: [.text("[来自 tool_call \(callID) · observe_scene · \(label)]"), part],
            visualSummary: "\(label)（亮度 \(String(format: "%.2f", telemetry.meanLuma))）",
            needsThinkingNext: snapshot.shootPlan == nil
        )
    }

    private func runScanEnvironment(callID: String, args: AgentJSONValue) async throws -> ToolOutcome {
        let ctx = await bridge.currentShootingContext()
        if ctx.policy == .publicSpace {
            return ToolOutcome(json: compactJSON(["ok": false, "error": "公共静音场合严禁环视扫描陌生人，请改用 observe_scene 或调焦拍摄。"]))
        }
        if ctx.role == .soloPropped || ctx.actuator.isStationaryProp {
            return ToolOutcome(json: compactJSON(["ok": false, "error": "固定自拍模式手机静止，不可扫视房间，请用 observe_scene 看当前光线。"]))
        }

        let speech = nonEmptySanitized(args["while_acting_speech"]?.stringValue)
        snapshot.phase = .scanning
        if let speech { snapshot.latestSubtitle = speech }
        await publishSnapshot()

        let frames = try await bridge.scanEnvironment(whileActingSpeech: speech)
        await refreshContextIntoSnapshot()
        await publishSnapshot()

        var parts: [DeepSeekContentPart] = []
        var meta: [AgentJSONValue] = []
        for (i, frame) in frames.prefix(5).enumerated() {
            parts.append(.text("[来自 tool_call \(callID) · scan_environment · 第\(i + 1)帧 yaw \(String(format: "%.0f°", frame.yawDegrees)) \(frame.note)]"))
            parts.append(makeImagePart(frame.jpegData, preset: .viewfinder, detailOverride: .low))
            meta.append(.object(["yaw_deg": .number(frame.yawDegrees), "note": .string(frame.note)]))
        }
        return ToolOutcome(
            json: compactJSON(["ok": true, "keyframe_count": .number(Double(frames.count)), "keyframes": .array(meta)]),
            visualParts: parts,
            visualSummary: "3 点光线快扫（\(frames.count) 帧）",
            needsThinkingNext: true
        )
    }

    private func runMoveCamera(callID: String, args: AgentJSONValue) async throws -> ToolOutcome {
        let ctx = await bridge.currentShootingContext()
        if ctx.role == .soloPropped || ctx.actuator.isStationaryProp {
            return ToolOutcome(json: compactJSON(["ok": false, "error": "当前是固定自拍模式（手机静止），禁止挪动手机！请改用 speak_and_direct 指挥人移步或 configure_camera 调焦。"]))
        }

        let yaw = min(max(args["yaw_delta_deg"]?.doubleValue ?? 0.0, -180.0), 180.0)
        let pitch = min(max(args["pitch_delta_deg"]?.doubleValue ?? 0.0, -45.0), 45.0)
        let speech = nonEmptySanitized(args["while_acting_speech"]?.stringValue)

        snapshot.phase = .movingCamera
        if ctx.role == .handheldPhotographer && !ctx.actuator.isGimbalConnected {
            let dir = Self.derivedHumanDirection(yawDeltaDeg: yaw, pitchDeltaDeg: pitch)
            snapshot.humanMoveDirection = dir
            snapshot.humanMoveHint = speech ?? dir?.defaultShortLabel ?? "微调角度"
            snapshot.latestSubtitle = snapshot.humanMoveHint ?? ""
        } else {
            snapshot.humanMoveDirection = nil
            snapshot.humanMoveHint = nil
            if let speech { snapshot.latestSubtitle = speech }
        }
        await publishSnapshot()

        let result: AgentMoveResult
        do {
            result = try await bridge.moveCamera(yawDeltaDeg: yaw, pitchDeltaDeg: pitch, whileActingSpeech: speech)
        } catch {
            snapshot.humanMoveDirection = nil
            snapshot.humanMoveHint = nil
            await publishSnapshot()
            throw error
        }
        snapshot.humanMoveDirection = nil
        snapshot.humanMoveHint = nil
        await refreshContextIntoSnapshot()
        await publishSnapshot()

        let part = makeImagePart(result.jpegData, preset: .viewfinder, detailOverride: .low)
        return ToolOutcome(
            json: compactJSON([
                "ok": true, "moved_by_gimbal": .bool(result.movedByGimbal),
                "clamped_yaw_delta_deg": .number(yaw), "clamped_pitch_delta_deg": .number(pitch),
                "actual_yaw_deg": .number(result.actualYawDeg), "actual_pitch_deg": .number(result.actualPitchDeg),
                "note": .string(result.note)
            ]),
            visualParts: [.text("[来自 tool_call \(callID) · move_camera · yaw \(String(format: "%.0f°", result.actualYawDeg))]"), part],
            visualSummary: "调整镜头后画面（yaw \(String(format: "%.0f°", result.actualYawDeg))）"
        )
    }

    private func runConfigureCamera(args: AgentJSONValue) async throws -> ToolOutcome {
        let (_, capabilities) = await bridge.currentTelemetryAndCapabilities()
        let rawZoom = args["zoom_factor"]?.doubleValue.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let clampedZoom: Double? = rawZoom.flatMap { requested in
            capabilities.availableZoomFactors.min(by: { abs($0 - requested) < abs($1 - requested) })
        }
        let clampedEV = args["ev_bias"]?.doubleValue.map { min(max($0, -2.0), 2.0) }
        let clampedWB = args["wb_kelvin"]?.doubleValue.map { min(max($0, 2500.0), 9000.0) }
        let intent = args["optical_intent"]?.stringValue.flatMap { OpticalIntent(rawValue: $0) }
        let rawLUT = args["film_lut_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validLUT: String? = rawLUT.flatMap { (id: String) -> String? in
            let lower = id.lowercased()
            if lower.isEmpty || lower == "none" || lower == "original" {
                return ""
            }
            if PromptBuilder.builtInLUTIDs.contains(id) || (id.hasPrefix("dna_") && id.count > 4) {
                return id
            }
            return nil
        }
        let supportedAspects: Set<String> = ["4:3", "16:9", "1:1"]
        let rawAspect = args["aspect_ratio"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAspect = rawAspect.flatMap { supportedAspects.contains($0) ? $0 : nil }
        let trackingEnabled = args["tracking_enabled"]?.boolValue
        let framingMode = args["framing_mode"]?.stringValue.flatMap { GimbalFramingMode(tolerant: $0) }

        let note = try await bridge.configureCamera(
            zoomFactor: clampedZoom, evBias: clampedEV, wbKelvin: clampedWB,
            opticalIntent: intent, filmLUTID: validLUT, aspectRatio: resolvedAspect,
            trackingEnabled: trackingEnabled, framingMode: framingMode
        )
        await refreshContextIntoSnapshot()
        await publishSnapshot()

        return ToolOutcome(json: compactJSON([
            "ok": true, "note": .string(note),
            "applied_zoom": clampedZoom.map { .number($0) } ?? .null,
            "applied_ev_bias": clampedEV.map { .number($0) } ?? .null,
            "applied_film_lut_id": validLUT.map { .string($0) } ?? .null,
            "applied_aspect_ratio": resolvedAspect.map { .string($0) } ?? .null
        ]))
    }

    private func runControlStudioLight(args: AgentJSONValue) async throws -> ToolOutcome {
        let requestedMode = decodeTolerantEnum(StudioLightMode.self, from: args["mode"], default: .off)
        let warmth = decodeTolerantEnum(StudioLightWarmth.self, from: args["warmth"], default: .warm)
        let ctx = await bridge.currentShootingContext()
        // Front camera has no rear LED torch; resolve cleanly to `.screenRing` so UI softbox stays in sync.
        let effectiveMode: StudioLightMode = (requestedMode == .rearTorch && !ctx.isRearCamera) ? .screenRing : requestedMode
        let intensity = effectiveMode == .off ? 0.0 : min(max(args["intensity"]?.doubleValue ?? 0.65, 0.1), 1.0)

        let note = try await bridge.controlStudioLight(mode: effectiveMode, warmth: warmth, intensity: intensity)
        snapshot.studioLightMode = effectiveMode
        snapshot.studioLightWarmth = warmth
        snapshot.studioLightIntensity = intensity
        await publishSnapshot()

        return ToolOutcome(json: compactJSON([
            "ok": true, "mode": .string(effectiveMode.rawValue), "warmth": .string(warmth.rawValue),
            "intensity": .number(intensity), "note": .string(note)
        ]))
    }

    private func runUpdateShootPlan(args: AgentJSONValue) async -> ToolOutcome {
        guard let data = args.compactJSONString().data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ShootPlan.self, from: data) else {
            return ToolOutcome(json: compactJSON(["ok": false, "error": "计划参数解析失败，请提供 mission_goal 与 shots。"]))
        }
        var plan = decoded.mergedPreservingProgress(from: snapshot.shootPlan).clamped()
        plan.missionGoal = AgentPromptBuilder.sanitizeSpokenCopy(plan.missionGoal)
        plan.targetStyle = AgentPromptBuilder.sanitizeSpokenCopy(plan.targetStyle)
        plan.roomNotes = AgentPromptBuilder.sanitizeSpokenCopy(plan.roomNotes)
        plan.shots = plan.shots.map { shot in
            var copy = shot
            copy.title = AgentPromptBuilder.sanitizeSpokenCopy(shot.title)
            copy.directionNote = AgentPromptBuilder.sanitizeSpokenCopy(shot.directionNote)
            return copy.clamped()
        }
        snapshot.shootPlan = plan
        await publishSnapshot()

        return ToolOutcome(json: compactJSON([
            "ok": true, "progress": .string(plan.progressText),
            "active_shot_id": plan.activeShot.map { .string($0.id) } ?? .null
        ]))
    }

    private func runSpeakAndDirect(callID: String, args: AgentJSONValue, generation gen: UInt64) async throws -> ToolOutcome {
        let speech = AgentPromptBuilder.sanitizeSpokenCopy(args["speech"]?.stringValue ?? "")
        let expectReply = args["expect_reply"]?.boolValue ?? false
        let waitForReady = args["wait_for_ready"]?.boolValue ?? false
        let maxWait = min(max(args["max_wait_seconds"]?.doubleValue ?? 8.0, 3.0), 10.0)

        snapshot.latestSubtitle = speech
        snapshot.phase = waitForReady ? .waitingForUser : .speaking
        await publishSnapshot()

        let result = try await bridge.speakAndDirect(
            speech: speech, expectReply: expectReply, waitForReady: waitForReady, maxWaitSeconds: maxWait
        )
        if let heard = result.heardReply { snapshot.latestHeardText = heard }
        if isActive(gen) { await publishSnapshot() }

        var visualParts: [DeepSeekContentPart] = []
        var visualSummary: String?
        if let frame = result.latestFrameJPEG, !frame.isEmpty {
            let reason = result.triggerReason ?? "ready"
            visualParts = [
                .text("[来自 tool_call \(callID) · speak_and_direct(wait_for_ready) · 触发：\(reason)]"),
                makeImagePart(frame, preset: .viewfinder, detailOverride: .low)
            ]
            visualSummary = "等待就绪后画面（\(reason)）"
        }

        var response: [String: AgentJSONValue] = [
            "ok": true, "spoken": .string(speech),
            "interrupted": .bool(result.interrupted), "timed_out": .bool(result.timedOut)
        ]
        if let heard = result.heardReply { response["heard_reply"] = .string(heard) }
        if let trigger = result.triggerReason { response["trigger_reason"] = .string(trigger) }
        return ToolOutcome(json: compactJSON(response), visualParts: visualParts, visualSummary: visualSummary)
    }

    private func runCaptureShot(callID: String, args: AgentJSONValue) async throws -> ToolOutcome {
        let reqID = args["plan_shot_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPlanID = (reqID?.isEmpty == false ? reqID : nil) ?? snapshot.shootPlan?.activeShot?.id

        if let pid = resolvedPlanID, let planned = snapshot.shootPlan?.shot(withID: pid), planned.hasReachedMaxAttempts {
            return ToolOutcome(json: compactJSON([
                "ok": false, "max_attempts_reached": true,
                "reason": .string("镜头 \(pid) 已尝试满 \(PlannedShot.maxAttempts) 次！禁止继续重拍，请直接择优通过或推进下一镜头/收工。")
            ]))
        }

        let preSpeech = nonEmptySanitized(args["pre_speech"]?.stringValue)
        let countdown = min(max(args["countdown_from"]?.intValue ?? 0, 0), 5)
        let style = decodeTolerantEnum(AgentCaptureStyle.self, from: args["style"], default: .candidMotion)
        let saveRAW = style.isMultiFrameBurst ? false : (args["save_raw"]?.boolValue ?? false)

        if let preSpeech { snapshot.latestSubtitle = preSpeech }
        snapshot.activeCountdown = countdown > 0 ? countdown : nil
        snapshot.phase = .capturing
        await publishSnapshot()

        isCapturingShutter = true
        let outcome: AgentCaptureOutcome
        do {
            outcome = try await bridge.captureShot(
                planShotID: resolvedPlanID, preSpeech: preSpeech,
                countdownFrom: countdown, style: style, saveRAW: saveRAW
            )
        } catch {
            isCapturingShutter = false
            snapshot.activeCountdown = nil
            await publishSnapshot()
            throw error
        }
        isCapturingShutter = false
        snapshot.activeCountdown = nil

        let shot = outcome.shot
        lastCapturedShotID = shot.shotID
        snapshot.capturedShots.append(shot)
        if let plan = snapshot.shootPlan {
            snapshot.shootPlan = plan.recordingCapture(shotID: shot.shotID, planShotID: shot.planShotID ?? resolvedPlanID)
        }
        await publishSnapshot()
        await bridge.playImmediatePostShutterComfort()

        var parts: [DeepSeekContentPart] = []
        if !outcome.inspectionJPEG.isEmpty {
            parts = [
                .text("[来自 tool_call \(callID) · capture_shot · shot_id=\(shot.shotID) · 请严格审片并调用 mark_shot_verdict]"),
                makeImagePart(outcome.inspectionJPEG, preset: .darkroom, detailOverride: .high)
            ]
        }

        let attemptsNow = (shot.planShotID ?? resolvedPlanID).flatMap { snapshot.shootPlan?.shot(withID: $0)?.attempts } ?? 1
        return ToolOutcome(
            json: compactJSON([
                "ok": true, "shot_id": .string(shot.shotID),
                "plan_shot_id": (shot.planShotID ?? resolvedPlanID).map { .string($0) } ?? .null,
                "attempt_number": .number(Double(attemptsNow)),
                "max_attempts": .number(Double(PlannedShot.maxAttempts)),
                "saved_to_photos": .bool(shot.phAssetLocalID != nil)
            ]),
            visualParts: parts,
            visualSummary: "实拍成片 \(shot.shotID)",
            needsThinkingNext: true
        )
    }

    private func runMarkShotVerdict(args: AgentJSONValue) async -> ToolOutcome {
        let rawID = args["shot_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateID = (rawID?.isEmpty == false ? rawID : nil) ?? lastCapturedShotID ?? snapshot.capturedShots.last?.shotID
        guard let shotID = candidateID,
              let idx = snapshot.capturedShots.firstIndex(where: { $0.shotID == shotID }) else {
            return ToolOutcome(json: compactJSON(["ok": false, "error": "未找到对应 shot_id，请使用 capture_shot 返回的 shot_id。"]))
        }

        var passed = args["passed"]?.boolValue ?? false
        let critique = AgentPromptBuilder.sanitizeSpokenCopy(args["critique"]?.stringValue ?? "")
        let spokenFeedback = AgentPromptBuilder.sanitizeSpokenCopy(args["spoken_feedback"]?.stringValue ?? "")
        let reqPlanID = args["plan_shot_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let planID = (reqPlanID?.isEmpty == false ? reqPlanID : nil) ?? snapshot.capturedShots[idx].planShotID

        var cappedToBest = false
        if !passed, let pid = planID, let planned = snapshot.shootPlan?.shot(withID: pid), planned.hasReachedMaxAttempts {
            passed = true
            cappedToBest = true
        }

        snapshot.capturedShots[idx] = snapshot.capturedShots[idx].withVerdict(passed: passed, reason: critique)
        if let plan = snapshot.shootPlan {
            snapshot.shootPlan = plan.applyingVerdict(planShotID: planID, shotID: shotID, passed: passed, critique: critique)
        }
        if let lastIdx = liveVisuals.indices.last, liveVisuals[lastIdx].summary.contains(shotID) {
            liveVisuals[lastIdx].summary += "（\(passed ? "通过" : "重拍")：\(critique)）"
        }

        if !spokenFeedback.isEmpty {
            snapshot.latestSubtitle = spokenFeedback
            snapshot.phase = .speaking
            await publishSnapshot()
            _ = try? await bridge.speakAndDirect(speech: spokenFeedback, expectReply: false, waitForReady: false, maxWaitSeconds: 0)
        } else {
            await publishSnapshot()
        }

        return ToolOutcome(json: compactJSON([
            "ok": true, "shot_id": .string(shotID), "passed": .bool(passed),
            "capped_at_max_attempts": .bool(cappedToBest),
            "plan_progress": .string(snapshot.shootPlan?.progressText ?? "无计划"),
            "all_passed": .bool(snapshot.shootPlan?.isComplete ?? false),
            "next_shot_id": snapshot.shootPlan?.activeShot.map { .string($0.id) } ?? .null
        ]))
    }

    private func runFinishShoot(args: AgentJSONValue, generation gen: UInt64) async -> ToolOutcome {
        let summary = nonEmptySanitized(args["summary_speech"]?.stringValue)
            ?? "收工！这组片子稳稳出片，挑了几张最绝的给你！"
        let validIDs = Set(snapshot.capturedShots.map(\.shotID))
        var curated = (args["top_shot_ids"]?.arrayValue ?? [])
            .compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { validIDs.contains($0) }
        if curated.isEmpty { curated = snapshot.passedShots.map(\.shotID) }
        if curated.isEmpty, let last = snapshot.capturedShots.last { curated = [last.shotID] }

        _ = try? await bridge.controlStudioLight(mode: .off, warmth: snapshot.studioLightWarmth, intensity: 0.0)
        snapshot.studioLightMode = .off
        snapshot.studioLightIntensity = 0.0
        snapshot.topShotIDs = curated
        snapshot.wrapSummary = summary
        snapshot.latestSubtitle = summary
        snapshot.activeCountdown = nil
        snapshot.humanMoveDirection = nil
        snapshot.humanMoveHint = nil
        snapshot.phase = .speaking
        await publishSnapshot()

        let speakRes = try? await bridge.speakAndDirect(speech: summary, expectReply: false, waitForReady: false, maxWaitSeconds: 0)
        guard isActive(gen), pendingBargeIns.isEmpty, speakRes?.interrupted != true else {
            snapshot.wrapSummary = nil
            return ToolOutcome(
                json: compactJSON(["ok": false, "status": "cancelled_by_user"]),
                finishedShoot: false
            )
        }
        snapshot.phase = .finished
        await publishSnapshot()

        return ToolOutcome(
            json: compactJSON(["ok": true, "finished": true, "top_shot_ids": .array(curated.map { .string($0) })]),
            finishedShoot: true
        )
    }

    // MARK: - Helpers

    private func nonEmptySanitized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = AgentPromptBuilder.sanitizeSpokenCopy(raw)
        return clean.isEmpty ? nil : clean
    }

    private func decodeTolerantEnum<T: Decodable>(_ type: T.Type, from value: AgentJSONValue?, default fallback: T) -> T {
        guard let value, let data = try? JSONEncoder().encode(value),
              let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            return fallback
        }
        return decoded
    }

    private func makeImagePart(_ rawData: Data, preset: ImageEncodingPreset, detailOverride: ImageDetailLevel) -> DeepSeekContentPart {
        if let encoded = try? ImageEncoder.encodeOrPassthroughJPEG(imageData: rawData, preset: preset) {
            return .imageURL(DeepSeekImageURL(url: encoded.dataURI, detail: detailOverride))
        }
        return .imageURL(DeepSeekImageURL(url: "data:image/jpeg;base64,\(rawData.base64EncodedString())", detail: detailOverride))
    }

    internal static func derivedHumanDirection(yawDeltaDeg: Double, pitchDeltaDeg: Double) -> FramingDirection? {
        if abs(yawDeltaDeg) >= abs(pitchDeltaDeg), abs(yawDeltaDeg) >= 2.0 {
            return yawDeltaDeg > 0 ? .right : .left
        }
        if abs(pitchDeltaDeg) >= 2.0 {
            return pitchDeltaDeg > 0 ? .tiltUp : .tiltDown
        }
        return nil
    }
}
