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

        let (part, kb) = makeAgentFastImagePart(jpeg)
        let label = highRes ? "高清观察" : "实时画面"
        FuguangLog.info("Agent observe_scene encoded \(kb)KB frame", category: .agent)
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

        let speech = nonEmptyTrimmed(args["while_acting_speech"]?.stringValue)
        snapshot.phase = .scanning
        if let speech { snapshot.latestSubtitle = speech }
        await publishSnapshot()

        let frames = try await bridge.scanEnvironment(whileActingSpeech: speech)
        Self.logScanEnvironment(keyframes: frames.count, speech: speech)
        await refreshContextIntoSnapshot()
        await publishSnapshot()

        var parts: [DeepSeekContentPart] = []
        var meta: [AgentJSONValue] = []
        for (i, frame) in frames.prefix(5).enumerated() {
            parts.append(.text("[来自 tool_call \(callID) · scan_environment · 第\(i + 1)帧 yaw \(String(format: "%.0f°", frame.yawDegrees)) \(frame.note)]"))
            let (part, _) = makeAgentFastImagePart(frame.jpegData)
            parts.append(part)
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
        let speech = nonEmptyTrimmed(args["while_acting_speech"]?.stringValue)
        Self.logMoveCamera(yaw: yaw, pitch: pitch, speech: speech)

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

        let (part, _) = makeAgentFastImagePart(result.jpegData)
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

        Self.logConfigureCamera(zoom: clampedZoom, ev: clampedEV, lut: validLUT, wb: clampedWB, aspect: resolvedAspect)
        let note = try await bridge.configureCamera(
            zoomFactor: clampedZoom, evBias: clampedEV, wbKelvin: clampedWB,
            opticalIntent: intent, filmLUTID: validLUT, aspectRatio: resolvedAspect,
            trackingEnabled: trackingEnabled, framingMode: framingMode
        )
        await refreshContextIntoSnapshot()
        if let lookSummary = Self.formatLookSummary(zoom: clampedZoom, evBias: clampedEV, lutID: validLUT) {
            snapshot.activeLookLabel = lookSummary
            snapshot.activeToolToast = "✨ 已调好：\(lookSummary)"
        }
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

        Self.logControlStudioLight(mode: effectiveMode, warmth: warmth, intensity: intensity)
        let previousLightMode = snapshot.studioLightMode
        let note = try await bridge.controlStudioLight(mode: effectiveMode, warmth: warmth, intensity: intensity)
        snapshot.studioLightMode = effectiveMode
        snapshot.studioLightWarmth = warmth
        snapshot.studioLightIntensity = intensity
        if effectiveMode == .off {
            if previousLightMode != .off {
                snapshot.activeToolToast = "已关闭柔光补光"
            }
        } else {
            snapshot.activeToolToast = effectiveMode == .screenRing ? "💡 已开启柔和暖补光" : "💡 已开启微光眼神灯"
        }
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
        Self.logUpdateShootPlan(goal: plan.missionGoal, shotCount: plan.shots.count)
        await publishSnapshot()

        return ToolOutcome(json: compactJSON([
            "ok": true, "progress": .string(plan.progressText),
            "active_shot_id": plan.activeShot.map { .string($0.id) } ?? .null
        ]))
    }

    private func runSpeakAndDirect(callID: String, args: AgentJSONValue, generation gen: UInt64) async throws -> ToolOutcome {
        let speech = (args["speech"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let expectReply = args["expect_reply"]?.boolValue ?? false
        let waitForReady = args["wait_for_ready"]?.boolValue ?? false
        let maxWait = min(max(args["max_wait_seconds"]?.doubleValue ?? 4.0, 2.0), 6.0)
        let isDuplicate = Self.isNearDuplicateSpeech(speech, previous: lastSpokenDirectionText)
        let keepWaitWithoutRepeat = isDuplicate && waitForReady && consecutiveSpeakWithoutCaptureCount == 0
        if isDuplicate && !keepWaitWithoutRepeat {
            consecutiveSpeakWithoutCaptureCount += 1
            FuguangLog.warning("DUPLICATE_SPEECH_BLOCKED speak_and_direct(speech=\"\(Self.previewText(speech))\")", category: .agent)
            return ToolOutcome(json: compactJSON([
                "ok": false,
                "duplicate_speech_blocked": true,
                "instruction": "你刚才已经说过相同指令，系统已拦截复读！禁止再重复指挥，请立刻基于当前画面调用 capture_shot(countdown_from: 0) 抓拍，或换全新角度/直接 finish_shoot！"
            ]))
        }
        let effectiveSpeech = keepWaitWithoutRepeat ? "" : speech
        if keepWaitWithoutRepeat {
            FuguangLog.info(
                "Tool speak_and_direct DUPLICATE_SPEECH_SKIPPED_KEEP_WAIT (wait=true max=\(String(format: "%.1fs", maxWait)))",
                category: .agent
            )
        } else {
            Self.logSpeakAndDirectStart(speech: speech, waitForReady: waitForReady, maxWait: maxWait)
            snapshot.latestSubtitle = speech
            snapshot.phase = .speaking
            await publishSnapshot()
        }

        let result = try await bridge.speakAndDirect(
            speech: effectiveSpeech, expectReply: expectReply, waitForReady: waitForReady, maxWaitSeconds: maxWait
        )
        if !effectiveSpeech.isEmpty {
            lastSpokenDirectionText = effectiveSpeech
        }
        if !speech.isEmpty {
            consecutiveSpeakWithoutCaptureCount += 1
        }
        if let heard = result.heardReply { snapshot.latestHeardText = heard }
        if isActive(gen) { await publishSnapshot() }

        var visualParts: [DeepSeekContentPart] = []
        var visualSummary: String?
        var frameKB: Int?
        if let frame = result.latestFrameJPEG, !frame.isEmpty {
            let reason = result.triggerReason ?? "ready"
            let (part, kb) = makeAgentFastImagePart(frame)
            frameKB = kb
            visualParts = [
                .text("[来自 tool_call \(callID) · speak_and_direct(wait_for_ready) · 触发：\(reason) · 用户已摆好姿势，请看最新画面：若姿态大致到位请直接调用 capture_shot(countdown_from: 0) 瞬拍，严禁重复指挥同一动作！]"),
                part
            ]
            visualSummary = "等待就绪后画面（\(reason)）"
        }

        let antiLoopWarned = consecutiveSpeakWithoutCaptureCount >= 2
        Self.logSpeakAndDirectResult(waitForReady: waitForReady, result: result, frameKB: frameKB, antiLoopWarned: antiLoopWarned)
        var response: [String: AgentJSONValue] = [
            "ok": true, "spoken": .string(speech),
            "interrupted": .bool(result.interrupted), "timed_out": .bool(result.timedOut)
        ]
        if let heard = result.heardReply { response["heard_reply"] = .string(heard) }
        if let trigger = result.triggerReason { response["trigger_reason"] = .string(trigger) }
        if antiLoopWarned {
            response["anti_loop_warning"] = "你已连续指挥 2 轮未按快门！下一轮必须调用 capture_shot(countdown_from: 0) 抓拍或 finish_shoot，严禁继续光说不拍！"
        }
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

        let preSpeech = nonEmptyTrimmed(args["pre_speech"]?.stringValue)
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
        lastSpokenDirectionText = ""
        consecutiveSpeakWithoutCaptureCount = 0
        snapshot.capturedShots.append(shot)
        if let plan = snapshot.shootPlan {
            snapshot.shootPlan = plan.recordingCapture(shotID: shot.shotID, planShotID: shot.planShotID ?? resolvedPlanID)
        }
        await publishSnapshot()
        await bridge.playImmediatePostShutterComfort()

        var parts: [DeepSeekContentPart] = []
        var encodedKB = 0
        if !outcome.inspectionJPEG.isEmpty {
            let (part, kb) = makeAgentFastImagePart(outcome.inspectionJPEG)
            encodedKB = kb
            parts = [
                .text("[来自 tool_call \(callID) · capture_shot · shot_id=\(shot.shotID) · 请严格诚实审片并调用 mark_shot_verdict]"),
                part
            ]
        }
        Self.logCaptureShot(style: style, countdown: countdown, preSpeech: preSpeech, shotID: shot.shotID, sizeKB: encodedKB)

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
        if snapshot.capturedShots[idx].verdictPassed != nil {
            FuguangLog.warning("ALREADY_VERDICTED_BLOCKED mark_shot_verdict(shot=\(Self.shortShotID(shotID)))", category: .agent)
            return ToolOutcome(json: compactJSON([
                "ok": false,
                "already_verdicted": true,
                "shot_id": .string(shotID),
                "next_action": "该张已评完！严禁再次对同一 shot_id 调用 mark_shot_verdict，请立刻推进下一张拍摄（configure_camera + speak_and_direct 或 capture_shot）或调用 finish_shoot！"
            ]))
        }

        var passed = args["passed"]?.boolValue ?? false
        let critique = (args["critique"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let spokenFeedback = (args["spoken_feedback"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawScore = args["score"]?.intValue.map { min(max($0, 1), 10) }
        let issues = (args["issues"]?.arrayValue ?? [])
            .compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(3)
        let reqPlanID = args["plan_shot_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let planID = (reqPlanID?.isEmpty == false ? reqPlanID : nil) ?? snapshot.capturedShots[idx].planShotID

        var cappedToBest = false
        if !passed, let pid = planID, let planned = snapshot.shootPlan?.shot(withID: pid), planned.hasReachedMaxAttempts {
            passed = true
            cappedToBest = true
        }

        if rawScore != nil || !issues.isEmpty {
            snapshot.capturedShots[idx] = snapshot.capturedShots[idx].withCriticEvaluation(
                passed: passed,
                reason: critique,
                score: rawScore.map { $0 * 10 },
                issues: Array(issues)
            )
        } else {
            snapshot.capturedShots[idx] = snapshot.capturedShots[idx].withVerdict(passed: passed, reason: critique)
        }
        if let plan = snapshot.shootPlan {
            snapshot.shootPlan = plan.applyingVerdict(planShotID: planID, shotID: shotID, passed: passed, critique: critique)
        }
        if let lastIdx = liveVisuals.indices.last, liveVisuals[lastIdx].summary.contains(shotID) {
            liveVisuals[lastIdx].summary += "（\(passed ? "通过" : "重拍")：\(critique)）"
        }

        Self.logMarkShotVerdict(
            shotID: shotID, passed: passed, score: rawScore, issues: Array(issues), spokenFeedback: spokenFeedback
        )
        if !spokenFeedback.isEmpty {
            snapshot.latestSubtitle = spokenFeedback
            snapshot.phase = .speaking
            await publishSnapshot()
            _ = try? await bridge.speakAndDirect(speech: spokenFeedback, expectReply: false, waitForReady: false, maxWaitSeconds: 0)
            lastSpokenDirectionText = spokenFeedback
        } else {
            await publishSnapshot()
        }

        return ToolOutcome(json: compactJSON([
            "ok": true, "shot_id": .string(shotID), "passed": .bool(passed),
            "capped_at_max_attempts": .bool(cappedToBest),
            "plan_progress": .string(snapshot.shootPlan?.progressText ?? "无计划"),
            "all_passed": .bool(snapshot.shootPlan?.isComplete ?? false),
            "next_shot_id": snapshot.shootPlan?.activeShot.map { .string($0.id) } ?? .null,
            "next_action": "点评已播报完毕，严禁再对同一 shot_id 调用 mark_shot_verdict。请立刻推进下一张升级画面或 finish_shoot！"
        ]))
    }

    private func runFinishShoot(args: AgentJSONValue, generation gen: UInt64) async -> ToolOutcome {
        let summary = nonEmptyTrimmed(args["summary_speech"]?.stringValue)
            ?? "收工！这组片子稳稳出片，挑了几张最绝的给你！"
        let validIDs = Set(snapshot.capturedShots.map(\.shotID))
        var curated = (args["top_shot_ids"]?.arrayValue ?? [])
            .compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { validIDs.contains($0) }
        if curated.isEmpty { curated = snapshot.passedShots.map(\.shotID) }
        if curated.isEmpty, let last = snapshot.capturedShots.last { curated = [last.shotID] }

        Self.logFinishShoot(topCount: curated.count, summary: summary)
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

    // MARK: - V6.0 Commercial Lifecycle Controls (Instant Shutter, Saved Sync & Lens Flip)

    /// Deterministic 1-tap instant capture triggered by the sculpted center shutter orb (`V6.0`):
    /// captures immediately (bypassing plan `maxAttempts`) and feeds the compact ~25KB photo back to the Agent.
    public func triggerUserInstantCapture() async {
        guard !isCapturingShutter, !isHandlingInstantCapture else { return }
        if messages.isEmpty {
            await startSession(initialGoal: nil, preserveSessionState: false)
            return
        }
        isHandlingInstantCapture = true
        defer { isHandlingInstantCapture = false }

        let captureGen = await cancelActiveRun(interruptHardware: true)
        guard generationID == captureGen else { return }
        sealOrphanToolCalls(status: "user_instant_capture")
        isPaused = false

        let resolvedPlanID = snapshot.shootPlan?.activeShot?.id
        snapshot.activeCountdown = nil
        snapshot.phase = .capturing
        await publishSnapshot()

        isCapturingShutter = true
        let outcome: AgentCaptureOutcome
        do {
            outcome = try await bridge.captureShot(
                planShotID: resolvedPlanID,
                preSpeech: nil,
                countdownFrom: 0,
                style: .stillCountdown,
                saveRAW: false
            )
        } catch {
            isCapturingShutter = false
            isPaused = true
            snapshot.phase = .paused
            snapshot.latestSubtitle = "刚才没拍上，点继续再试一次"
            await publishSnapshot()
            FuguangLog.warning("User instant capture failed", error: error, category: .agent)
            return
        }
        isCapturingShutter = false
        guard !isPaused, generationID == captureGen else { return }

        let shot = outcome.shot
        lastCapturedShotID = shot.shotID
        lastSpokenDirectionText = ""
        consecutiveSpeakWithoutCaptureCount = 0
        snapshot.capturedShots.append(shot)
        if let plan = snapshot.shootPlan {
            snapshot.shootPlan = plan.recordingCapture(shotID: shot.shotID, planShotID: shot.planShotID ?? resolvedPlanID)
        }
        snapshot.latestSubtitle = "咔嚓！正在审片…"
        snapshot.phase = .thinking
        await publishSnapshot()
        await bridge.playImmediatePostShutterComfort()

        guard !isPaused, generationID == captureGen else { return }
        var parts: [DeepSeekContentPart] = []
        if !outcome.inspectionJPEG.isEmpty {
            let (part, kb) = makeAgentFastImagePart(outcome.inspectionJPEG)
            FuguangLog.info("User instant capture \(shot.shotID) encoded \(kb)KB for Agent review", category: .agent)
            parts = [
                .text("[用户手动点快门已抓拍 · shot_id=\(shot.shotID) · 请严格诚实审片并立即调用 mark_shot_verdict 再带拍下一张升级画面！]"),
                part
            ]
        }
        await appendBatchedVisualObservation(parts: parts, summaries: ["用户手动快门成片 \(shot.shotID)"])
        guard !isPaused, generationID == captureGen else { return }
        nextStepNeedsThinking = true
        launchLoop()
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

    // MARK: - Helpers

    private func nonEmptyTrimmed(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    private func decodeTolerantEnum<T: Decodable>(_ type: T.Type, from value: AgentJSONValue?, default fallback: T) -> T {
        guard let value, let data = try? JSONEncoder().encode(value),
              let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            return fallback
        }
        return decoded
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
