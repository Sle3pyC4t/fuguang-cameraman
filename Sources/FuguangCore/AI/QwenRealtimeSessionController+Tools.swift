import Foundation

// MARK: - Realtime 8-Tool Hardware Execution Handlers

extension QwenRealtimeSessionController {

    internal func executeRealtimeTool(name: String, rawArguments: String) async -> RealtimeToolOutcome {
        let args = parseArguments(rawArguments)
        guard let tool = AgentToolName(tolerant: name) else {
            return RealtimeToolOutcome(json: compactJSON(["ok": false, "error": .string("未知工具：\(name)")]))
        }

        snapshot.lastToolSummary = tool.displayLabel
        do {
            switch tool {
            case .configureCamera:
                return try await runRealtimeConfigureCamera(args: args)
            case .moveCamera:
                return try await runRealtimeMoveCamera(args: args)
            case .scanEnvironment:
                return try await runRealtimeScanEnvironment(args: args)
            case .controlStudioLight:
                return try await runRealtimeControlStudioLight(args: args)
            case .updateShootPlan:
                return await runRealtimeUpdateShootPlan(args: args)
            case .captureShot:
                return try await runRealtimeCaptureShot(args: args)
            case .markShotVerdict:
                return await runRealtimeMarkShotVerdict(args: args)
            case .finishShoot:
                return await runRealtimeFinishShoot(args: args)
            case .observeScene:
                let (_, telemetry, _) = try await bridge.observeScene(highRes: args["high_res"]?.boolValue ?? false)
                return RealtimeToolOutcome(json: compactJSON([
                    "ok": true,
                    "zoom_factor": .number(telemetry.zoomFactor),
                    "mean_luma": .number(Double(telemetry.meanLuma))
                ]))
            case .speakAndDirect:
                return RealtimeToolOutcome(json: compactJSON([
                    "ok": true,
                    "note": "全双工模式请直接用你的声音对用户说话，无需调用 speak_and_direct。"
                ]))
            }
        } catch is CancellationError {
            return RealtimeToolOutcome(json: compactJSON(["ok": false, "status": "cancelled_by_user"]))
        } catch {
            FuguangLog.warning("Qwen-Omni tool \(tool.rawValue) failed", error: error, category: .agent)
            return RealtimeToolOutcome(json: compactJSON(["ok": false, "error": .string(error.localizedDescription)]))
        }
    }

    private func runRealtimeConfigureCamera(args: AgentJSONValue) async throws -> RealtimeToolOutcome {
        let (_, capabilities) = await bridge.currentTelemetryAndCapabilities()
        let rawZoom = args["zoom_factor"]?.doubleValue.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let clampedZoom: Double? = rawZoom.flatMap { requested in
            capabilities.availableZoomFactors.min(by: { abs($0 - requested) < abs($1 - requested) })
        }
        let clampedEV = args["ev_bias"]?.doubleValue.map { min(max($0, -2.0), 2.0) }
        let clampedWB = args["wb_kelvin"]?.doubleValue.map { min(max($0, 2500.0), 9000.0) }
        let intent = args["optical_intent"]?.stringValue.flatMap { OpticalIntent(rawValue: $0) }

        let rawLUT = args["film_lut_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validLUT: String? = rawLUT.flatMap { id in
            let lower = id.lowercased()
            if lower.isEmpty || lower == "none" || lower == "original" { return "" }
            if PromptBuilder.builtInLUTIDs.contains(id) || (id.hasPrefix("dna_") && id.count > 4) { return id }
            return nil
        }

        let supportedAspects: Set<String> = ["4:3", "16:9", "1:1"]
        let rawAspect = args["aspect_ratio"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAspect = rawAspect.flatMap { supportedAspects.contains($0) ? $0 : nil }
        let trackingEnabled = args["tracking_enabled"]?.boolValue
        let framingMode = args["framing_mode"]?.stringValue.flatMap { GimbalFramingMode(tolerant: $0) }

        let note = try await bridge.configureCamera(
            zoomFactor: clampedZoom,
            evBias: clampedEV,
            wbKelvin: clampedWB,
            opticalIntent: intent,
            filmLUTID: validLUT,
            aspectRatio: resolvedAspect,
            trackingEnabled: trackingEnabled,
            framingMode: framingMode
        )
        hasConfiguredLookInSession = true
        if let summary = Self.formatLookSummary(zoom: clampedZoom, evBias: clampedEV, lutID: validLUT) {
            snapshot.activeLookLabel = summary
            snapshot.activeToolToast = "✨ 已调好：\(summary)"
        }
        await refreshContextIntoSnapshot()
        await publishSnapshot()

        return RealtimeToolOutcome(json: compactJSON([
            "ok": true,
            "note": .string(note),
            "applied_zoom": clampedZoom.map { .number($0) } ?? .null,
            "applied_ev_bias": clampedEV.map { .number($0) } ?? .null,
            "applied_film_lut_id": validLUT.map { .string($0) } ?? .null,
            "applied_aspect_ratio": resolvedAspect.map { .string($0) } ?? .null
        ]))
    }

    private func runRealtimeMoveCamera(args: AgentJSONValue) async throws -> RealtimeToolOutcome {
        let ctx = await bridge.currentShootingContext()
        if ctx.role == .soloPropped || ctx.actuator.isStationaryProp {
            return RealtimeToolOutcome(json: compactJSON([
                "ok": false,
                "error": "当前是固定自拍模式（无云台），不能调用 move_camera；若需垫高手机请直接口头指导用户。"
            ]))
        }

        let yaw = min(max(args["yaw_delta_deg"]?.doubleValue ?? 0.0, -180.0), 180.0)
        let pitch = min(max(args["pitch_delta_deg"]?.doubleValue ?? 0.0, -45.0), 45.0)
        let speech = nonEmptySanitized(args["while_acting_speech"]?.stringValue)

        snapshot.phase = .movingCamera
        if ctx.role == .handheldPhotographer && !ctx.actuator.isGimbalConnected {
            let dir = FuguangAgentRuntime.derivedHumanDirection(yawDeltaDeg: yaw, pitchDeltaDeg: pitch)
            snapshot.humanMoveDirection = dir
            snapshot.humanMoveHint = speech ?? dir?.defaultShortLabel ?? "微调角度"
        }
        await publishSnapshot()

        let result: AgentMoveResult
        do {
            result = try await bridge.moveCamera(yawDeltaDeg: yaw, pitchDeltaDeg: pitch, whileActingSpeech: nil)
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

        return RealtimeToolOutcome(
            json: compactJSON([
                "ok": true,
                "moved_by_gimbal": .bool(result.movedByGimbal),
                "clamped_yaw_delta_deg": .number(yaw),
                "clamped_pitch_delta_deg": .number(pitch),
                "actual_yaw_deg": .number(result.actualYawDeg),
                "actual_pitch_deg": .number(result.actualPitchDeg),
                "note": .string(result.note)
            ]),
            followupJPEGs: result.jpegData.isEmpty ? [] : [result.jpegData]
        )
    }

    private func runRealtimeScanEnvironment(args: AgentJSONValue) async throws -> RealtimeToolOutcome {
        let ctx = await bridge.currentShootingContext()
        if ctx.policy == .publicSpace {
            return RealtimeToolOutcome(json: compactJSON([
                "ok": false,
                "error": "公共静音场合严禁环视扫描陌生人，请直接看当前实时画面带拍。"
            ]))
        }
        if ctx.role == .soloPropped || ctx.actuator.isStationaryProp {
            return RealtimeToolOutcome(json: compactJSON([
                "ok": false,
                "error": "固定自拍模式手机静止，禁止扫描房间。"
            ]))
        }

        snapshot.phase = .scanning
        await publishSnapshot()

        let frames = try await bridge.scanEnvironment(whileActingSpeech: nil)
        await refreshContextIntoSnapshot()
        await publishSnapshot()

        let meta: [AgentJSONValue] = frames.prefix(3).map { frame in
            .object(["yaw_deg": .number(frame.yawDegrees), "note": .string(frame.note)])
        }
        return RealtimeToolOutcome(
            json: compactJSON([
                "ok": true,
                "keyframe_count": .number(Double(frames.count)),
                "keyframes": .array(meta)
            ]),
            followupJPEGs: frames.prefix(3).map(\.jpegData).filter { !$0.isEmpty }
        )
    }

    private func runRealtimeControlStudioLight(args: AgentJSONValue) async throws -> RealtimeToolOutcome {
        let requestedMode = decodeTolerantEnum(StudioLightMode.self, from: args["mode"], default: .off)
        let warmth = decodeTolerantEnum(StudioLightWarmth.self, from: args["warmth"], default: .warm)
        let ctx = await bridge.currentShootingContext()
        let effectiveMode: StudioLightMode = (requestedMode == .rearTorch && !ctx.isRearCamera) ? .screenRing : requestedMode
        let intensity = effectiveMode == .off ? 0.0 : min(max(args["intensity"]?.doubleValue ?? 0.85, 0.1), 1.0)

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

        return RealtimeToolOutcome(json: compactJSON([
            "ok": true,
            "mode": .string(effectiveMode.rawValue),
            "warmth": .string(warmth.rawValue),
            "intensity": .number(intensity),
            "note": .string(note)
        ]))
    }

    private func runRealtimeUpdateShootPlan(args: AgentJSONValue) async -> RealtimeToolOutcome {
        guard let data = args.compactJSONString().data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ShootPlan.self, from: data) else {
            return RealtimeToolOutcome(json: compactJSON(["ok": false, "error": "计划参数解析失败，请提供 mission_goal 与 shots。"]))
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

        return RealtimeToolOutcome(json: compactJSON([
            "ok": true,
            "progress": .string(plan.progressText),
            "active_shot_id": plan.activeShot.map { .string($0.id) } ?? .null
        ]))
    }

    private func runRealtimeCaptureShot(args: AgentJSONValue) async throws -> RealtimeToolOutcome {
        let reqID = args["plan_shot_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPlanID = (reqID?.isEmpty == false ? reqID : nil) ?? snapshot.shootPlan?.activeShot?.id
        let bypassMaxAttempts = args["bypass_max_attempts"]?.boolValue ?? false

        if !bypassMaxAttempts,
           let pid = resolvedPlanID,
           let planned = snapshot.shootPlan?.shot(withID: pid),
           planned.hasReachedMaxAttempts {
            return RealtimeToolOutcome(json: compactJSON([
                "ok": false,
                "max_attempts_reached": true,
                "reason": .string("镜头 \(pid) 已尝试满 \(PlannedShot.maxAttempts) 次，请择优通过或切下一镜头/收工。")
            ]))
        }

        let startGen = generationID

        let countdown = min(max(args["countdown_from"]?.intValue ?? 0, 0), 5)
        let style = decodeTolerantEnum(AgentCaptureStyle.self, from: args["style"], default: .candidMotion)
        let saveRAW = style.isMultiFrameBurst ? false : (args["save_raw"]?.boolValue ?? false)

        snapshot.activeCountdown = countdown > 0 ? countdown : nil
        snapshot.phase = .capturing
        await publishSnapshot()

        isCapturingShutter = true
        let outcome: AgentCaptureOutcome
        do {
            // Realtime speaks its own countdown natively; pass `preSpeech: nil` so local TTS never talks over Qwen!
            outcome = try await bridge.captureShot(
                planShotID: resolvedPlanID,
                preSpeech: nil,
                countdownFrom: countdown,
                style: style,
                saveRAW: saveRAW
            )
        } catch {
            isCapturingShutter = false
            snapshot.activeCountdown = nil
            await publishSnapshot()
            throw error
        }
        isCapturingShutter = false
        snapshot.activeCountdown = nil

        var shot = outcome.shot
        lastCapturedShotID = shot.shotID
        snapshot.capturedShots.append(shot)
        let shotIndex = snapshot.capturedShots.count
        if let plan = snapshot.shootPlan {
            snapshot.shootPlan = plan.recordingCapture(shotID: shot.shotID, planShotID: shot.planShotID ?? resolvedPlanID)
        }
        if !isPaused {
            snapshot.latestSubtitle = "咔嚓！正在放大审片…"
            snapshot.phase = .thinking
        }
        await publishSnapshot()
        await bridge.playImmediatePostShutterComfort()

        // Dual-Brain: run flagship Vision Critic on the real captured photo so Realtime speaks honest critique.
        var criticVerdict: ShotCriticVerdict?
        var appliedUpgradeDesc: String?
        if !outcome.inspectionJPEG.isEmpty,
           let activeConfiguration,
           let activeAPIKey {
            let ctx = await bridge.currentShootingContext()
            let (_, capabilities) = await bridge.currentTelemetryAndCapabilities()
            if let verdict = await visionCritic.critiqueCapturedShot(
                jpegData: outcome.inspectionJPEG,
                shotIndex: shotIndex,
                previousIssues: lastCriticIssues,
                isFrontCamera: !ctx.isRearCamera,
                capabilities: capabilities,
                configuration: activeConfiguration,
                apiKey: activeAPIKey
            ) {
                criticVerdict = verdict
                lastCriticIssues = verdict.flaws
                shot = shot.withCriticEvaluation(
                    passed: verdict.passed,
                    reason: verdict.honestSummary,
                    score: verdict.score * 10,
                    issues: verdict.flaws
                )
                if let idx = snapshot.capturedShots.firstIndex(where: { $0.shotID == shot.shotID }) {
                    snapshot.capturedShots[idx] = shot
                }
                if let plan = snapshot.shootPlan {
                    snapshot.shootPlan = plan.applyingVerdict(
                        planShotID: shot.planShotID ?? resolvedPlanID,
                        shotID: shot.shotID,
                        passed: verdict.passed,
                        critique: verdict.honestSummary
                    )
                }
                guard startGen == generationID, !isPaused, !Task.isCancelled else {
                    await publishSnapshot()
                    return RealtimeToolOutcome(json: compactJSON(["ok": true, "shot_id": .string(shot.shotID)]))
                }
                if let upgrade = verdict.nextCameraUpgrade, !upgrade.isEmpty {
                    appliedUpgradeDesc = await applyAutoCameraFix(upgrade, isFrontCamera: !ctx.isRearCamera)
                }
                await publishSnapshot()
            }
        }

        let attemptsNow = (shot.planShotID ?? resolvedPlanID).flatMap { snapshot.shootPlan?.shot(withID: $0)?.attempts } ?? 1
        var outputDict: [String: AgentJSONValue] = [
            "ok": true,
            "shot_id": .string(shot.shotID),
            "plan_shot_id": (shot.planShotID ?? resolvedPlanID).map { .string($0) } ?? .null,
            "attempt_number": .number(Double(attemptsNow)),
            "max_attempts": .number(Double(PlannedShot.maxAttempts)),
            "saved_to_photos": .bool(shot.phAssetLocalID != nil),
            "inspection_image_appended": .bool(!outcome.inspectionJPEG.isEmpty)
        ]
        if let criticVerdict {
            outputDict["critic_passed"] = .bool(criticVerdict.passed)
            outputDict["critic_score_10"] = .number(Double(criticVerdict.score))
            outputDict["critic_honest_summary"] = .string(criticVerdict.honestSummary)
            outputDict["critic_flaws"] = .array(criticVerdict.flaws.map { .string($0) })
            if let nextCue = criticVerdict.nextCue { outputDict["critic_next_cue"] = .string(nextCue) }
            if let appliedUpgradeDesc { outputDict["auto_applied_upgrade"] = .string(appliedUpgradeDesc) }
        }
        return RealtimeToolOutcome(
            json: compactJSON(outputDict),
            followupJPEGs: outcome.inspectionJPEG.isEmpty ? [] : [outcome.inspectionJPEG]
        )
    }

    private func runRealtimeMarkShotVerdict(args: AgentJSONValue) async -> RealtimeToolOutcome {
        let rawID = args["shot_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateID = (rawID?.isEmpty == false ? rawID : nil) ?? lastCapturedShotID ?? snapshot.capturedShots.last?.shotID
        guard let shotID = candidateID,
              let idx = snapshot.capturedShots.firstIndex(where: { $0.shotID == shotID }) else {
            return RealtimeToolOutcome(json: compactJSON(["ok": false, "error": "未找到对应 shot_id。"]))
        }

        var passed = args["passed"]?.boolValue ?? false
        let critique = AgentPromptBuilder.sanitizeSpokenCopy(args["critique"]?.stringValue ?? "")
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
        await publishSnapshot()

        return RealtimeToolOutcome(json: compactJSON([
            "ok": true,
            "shot_id": .string(shotID),
            "passed": .bool(passed),
            "capped_at_max_attempts": .bool(cappedToBest),
            "plan_progress": .string(snapshot.shootPlan?.progressText ?? "无计划"),
            "all_passed": .bool(snapshot.shootPlan?.isComplete ?? false),
            "next_shot_id": snapshot.shootPlan?.activeShot.map { .string($0.id) } ?? .null
        ]))
    }

    private func runRealtimeFinishShoot(args: AgentJSONValue) async -> RealtimeToolOutcome {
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
        snapshot.phase = .finished
        await publishSnapshot()

        return RealtimeToolOutcome(
            json: compactJSON(["ok": true, "finished": true, "top_shot_ids": .array(curated.map { .string($0) })]),
            finishedShoot: true
        )
    }

    // MARK: - Helpers

    private func parseArguments(_ raw: String) -> AgentJSONValue {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(AgentJSONValue.self, from: data) else {
            return .object([:])
        }
        return decoded
    }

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
}
