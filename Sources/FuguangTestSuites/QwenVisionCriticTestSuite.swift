import Foundation
import FuguangCore

// MARK: - Deterministic Mock Vision Critic & Transport for V5.2 Dual-Brain Tests

internal struct NoOpVisionCritic: QwenVisionCriticProtocol {
    func diagnoseOpeningScene(
        jpegData: Data, telemetry: CameraTelemetry, capabilities: CameraCapabilityProfile,
        isFrontCamera: Bool, role: ShootingRole, policy: EnvironmentPolicy,
        configuration: QwenRealtimeConfiguration, apiKey: String
    ) async -> OpeningSceneDiagnosis? { nil }

    func critiqueCapturedShot(
        jpegData: Data, shotIndex: Int, previousIssues: [String], isFrontCamera: Bool,
        capabilities: CameraCapabilityProfile, configuration: QwenRealtimeConfiguration, apiKey: String
    ) async -> ShotCriticVerdict? { nil }
}

private struct StubDualBrainCritic: QwenVisionCriticProtocol {
    let opening: OpeningSceneDiagnosis?
    let critique: ShotCriticVerdict?

    func diagnoseOpeningScene(
        jpegData: Data, telemetry: CameraTelemetry, capabilities: CameraCapabilityProfile,
        isFrontCamera: Bool, role: ShootingRole, policy: EnvironmentPolicy,
        configuration: QwenRealtimeConfiguration, apiKey: String
    ) async -> OpeningSceneDiagnosis? { opening }

    func critiqueCapturedShot(
        jpegData: Data, shotIndex: Int, previousIssues: [String], isFrontCamera: Bool,
        capabilities: CameraCapabilityProfile, configuration: QwenRealtimeConfiguration, apiKey: String
    ) async -> ShotCriticVerdict? { critique }
}

private actor V52MockTransport: QwenRealtimeTransport {
    private var incoming: [String] = []
    private var waiters: [CheckedContinuation<String, Error>] = []
    private var isClosed = false
    private(set) var sent: [String] = []

    func connect(url: URL, headers: [String: String]) async throws { isClosed = false }
    func send(text: String) async throws {
        if isClosed { throw QwenRealtimeError.transportClosed(reason: "closed") }
        sent.append(text)
    }
    func receive() async throws -> String {
        if !incoming.isEmpty { return incoming.removeFirst() }
        if isClosed { throw QwenRealtimeError.transportClosed(reason: "eof") }
        return try await withCheckedThrowingContinuation { waiters.append($0) }
    }
    func close(code: URLSessionWebSocketTask.CloseCode, reason: String?) async {
        isClosed = true
        let pending = waiters; waiters.removeAll()
        for w in pending { w.resume(throwing: QwenRealtimeError.transportClosed(reason: reason)) }
    }
    func push(_ json: String) {
        if !waiters.isEmpty { waiters.removeFirst().resume(returning: json) }
        else { incoming.append(json) }
    }
    func enqueueHandshake() {
        push(#"{"type":"session.created","session":{"id":"v52_1"}}"#)
        push(#"{"type":"session.updated","session":{"id":"v52_1"}}"#)
    }
    func allSent() -> [String] { sent }
    func resetSent() { sent.removeAll() }
}

private actor V52MockBridge: AgentHardwareBridge {
    private(set) var configureCalls: [(zoom: Double?, ev: Double?, lut: String?)] = []
    private(set) var lightCalls: [StudioLightMode] = []
    private(set) var captureCalls = 0
    private let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0xFF, 0xD9])

    func currentShootingContext() async -> (actuator: ActuatorMode, role: ShootingRole, policy: EnvironmentPolicy, isRearCamera: Bool) {
        (.stationaryProp(orientationDegrees: 0), .soloPropped, .privateStudio, false)
    }
    func currentTelemetryAndCapabilities() async -> (CameraTelemetry, CameraCapabilityProfile) { (.neutral, .iPhone16Main) }
    func observeScene(highRes: Bool) async throws -> (jpegData: Data, telemetry: CameraTelemetry, actuator: ActuatorMode) {
        (sampleJPEG, .neutral, .stationaryProp(orientationDegrees: 0))
    }
    func scanEnvironment(whileActingSpeech: String?) async throws -> [AgentScanKeyframe] { [] }
    func moveCamera(yawDeltaDeg: Double, pitchDeltaDeg: Double, whileActingSpeech: String?) async throws -> AgentMoveResult {
        AgentMoveResult(movedByGimbal: false, actualYawDeg: 0, actualPitchDeg: 0, jpegData: sampleJPEG)
    }
    func configureCamera(
        zoomFactor: Double?, evBias: Double?, wbKelvin: Double?, opticalIntent: OpticalIntent?,
        filmLUTID: String?, aspectRatio: String?, trackingEnabled: Bool?, framingMode: GimbalFramingMode?
    ) async throws -> String {
        configureCalls.append((zoomFactor, evBias, filmLUTID))
        return "ok"
    }
    func controlStudioLight(mode: StudioLightMode, warmth: StudioLightWarmth, intensity: Double) async throws -> String {
        lightCalls.append(mode)
        return "ok"
    }
    func speakAndDirect(speech: String, expectReply: Bool, waitForReady: Bool, maxWaitSeconds: Double) async throws -> AgentSpeakResult {
        AgentSpeakResult()
    }
    func captureShot(planShotID: String?, preSpeech: String?, countdownFrom: Int, style: AgentCaptureStyle, saveRAW: Bool) async throws -> AgentCaptureOutcome {
        captureCalls += 1
        let shot = CapturedAgentShot(shotID: "v52_shot_\(captureCalls)", planShotID: planShotID)
        return AgentCaptureOutcome(shot: shot, inspectionJPEG: sampleJPEG)
    }
    func playImmediatePostShutterComfort() async {}
    func interruptSpeechAndWait() async {}
    func onSnapshotUpdated(_ snapshot: AgentSessionSnapshot) async {}
    func stats() -> (configures: [(zoom: Double?, ev: Double?, lut: String?)], lights: [StudioLightMode], captures: Int) {
        (configureCalls, lightCalls, captureCalls)
    }
}

// MARK: - V5.2 Dual-Brain Vision Critic & Commercial Safety-Net Suite

public enum QwenVisionCriticTestSuite {
    @discardableResult
    private static func waitUntil(
        timeoutSeconds: Double = 1.5,
        pollMillis: UInt64 = 20,
        _ condition: () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: pollMillis * 1_000_000)
        }
        return await condition()
    }

    public static func runAll(_ runner: inout TestRunner) async {

        await runner.runAsync("QwenVisionCriticTests.openingDiagnosisAndModelFallbackChain") {
            let host = "mock-critic-\(UUID().uuidString.prefix(8).lowercased()).local"
            let requestedModels = AILockedBox<[String]>([])
            let sawThinkingKey = AILockedBox<Bool>(false)

            AIMockHandlerRegistry.shared.register(host: host) { request, body in
                let parsed = try JSONDecoder().decode(AgentJSONValue.self, from: body)
                let model = parsed["model"]?.stringValue ?? ""
                requestedModels.set(requestedModels.get() + [model])
                if parsed["thinking"] != nil { sawThinkingKey.set(true) }

                // Simulate `qwen3.8-max` returning 404 -> MUST fall back to `qwen3-vl-plus` and cache it!
                if model == "qwen3.8-max" {
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (resp, Data(#"{"error":{"message":"model not found"}}"#.utf8))
                }
                let content = """
                {
                  "fatal_issues": ["头顶刺眼白色吸顶灯", "右下白色椅背遮挡"],
                  "auto_camera_fix": {
                    "zoom_factor": 2.1,
                    "ev_bias": -0.5,
                    "film_lut_id": "kodak_portra_400",
                    "studio_light_mode": "screenRing",
                    "studio_light_warmth": "warm",
                    "studio_light_intensity": 0.9
                  },
                  "opening_cue": "手机垫高避开头顶白灯"
                }
                """
                return try AITestHelpers.makeChatCompletionResponse(content: content, url: request.url!)
            }
            defer { AIMockHandlerRegistry.shared.unregister(host: host) }

            let sessionConfig = URLSessionConfiguration.ephemeral
            sessionConfig.protocolClasses = [AIMockURLProtocol.self]
            let critic = QwenVisionCriticClient(session: URLSession(configuration: sessionConfig), timeoutSeconds: 4.0)
            let qwenConfig = QwenRealtimeConfiguration(
                region: .custom,
                customWebSocketURLString: "wss://\(host)/api-ws/v1/realtime"
            )
            let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xD9])

            let first = await critic.diagnoseOpeningScene(
                jpegData: sampleJPEG, telemetry: .neutral, capabilities: .iPhone16Main,
                isFrontCamera: true, role: .soloPropped, policy: .privateStudio,
                configuration: qwenConfig, apiKey: "sk-bailian-test-key-1234"
            )
            let diag = try assertNotNil(first)
            try assertEqual(diag.modelUsed, "qwen3-vl-plus")
            try assertEqual(diag.fatalIssues.count, 2)
            try assertEqual(diag.autoCameraFix.zoomFactor, 2.0) // snapped to iPhone16Main [0.5, 1.0, 2.0]
            try assertEqual(diag.autoCameraFix.evBias, -0.5)
            try assertEqual(diag.autoCameraFix.filmLUTID, "kodak_portra_400")
            try assertEqual(diag.autoCameraFix.studioLightMode, .screenRing)
            try assertTrue(diag.openingCue.count <= 14)
            try assertFalse(sawThinkingKey.get())

            // Second call MUST hit cached `qwen3-vl-plus` directly with 0 wasted retries!
            _ = await critic.diagnoseOpeningScene(
                jpegData: sampleJPEG, telemetry: .neutral, capabilities: .iPhone16Main,
                isFrontCamera: true, role: .soloPropped, policy: .privateStudio,
                configuration: qwenConfig, apiKey: "sk-bailian-test-key-1234"
            )
            try assertEqual(requestedModels.get(), ["qwen3.8-max", "qwen3-vl-plus", "qwen3-vl-plus"])
        }

        await runner.runAsync("QwenVisionCriticTests.honestShotCritiqueAndSingleKeyDarkroomOmitsThinking") {
            let host = "mock-darkroom-\(UUID().uuidString.prefix(8).lowercased()).local"
            let capturedHasThinking = AILockedBox<Bool>(true)

            AIMockHandlerRegistry.shared.register(host: host) { request, body in
                let parsed = try JSONDecoder().decode(AgentJSONValue.self, from: body)
                capturedHasThinking.set(parsed["thinking"] != nil)
                if request.url?.path.contains("compatible-mode") == true && parsed["messages"]?.arrayValue?.first?["content"]?.stringValue?.contains("审片官") == true {
                    let content = """
                    {
                      "passed": false,
                      "score": 4,
                      "honest_summary": "头顶白灯刺眼，没笑略严肃",
                      "flaws": ["白色吸顶灯入镜", "手扶额头略严肃"],
                      "next_camera_upgrade": { "zoom_factor": 2.0, "ev_bias": -0.4, "film_lut_id": "fuji_classic_chrome" },
                      "next_cue": "手放杯沿微笑看镜头"
                    }
                    """
                    return try AITestHelpers.makeChatCompletionResponse(content: content, url: request.url!)
                }
                return try AITestHelpers.makeChatCompletionResponse(content: #"{"ok": true}"#, url: request.url!)
            }
            defer { AIMockHandlerRegistry.shared.unregister(host: host) }

            let sessionConfig = URLSessionConfiguration.ephemeral
            sessionConfig.protocolClasses = [AIMockURLProtocol.self]
            let session = URLSession(configuration: sessionConfig)

            let qwenConfig = QwenRealtimeConfiguration(
                region: .custom,
                customWebSocketURLString: "wss://\(host)/api-ws/v1/realtime"
            )
            let critic = QwenVisionCriticClient(session: session, timeoutSeconds: 4.0)
            let rawVerdict = await critic.critiqueCapturedShot(
                jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
                shotIndex: 1,
                previousIssues: ["头顶白灯"],
                isFrontCamera: true,
                capabilities: .iPhone16Main,
                configuration: qwenConfig,
                apiKey: "sk-bailian-test-key-5678"
            )
            let verdict = try assertNotNil(rawVerdict)
            try assertFalse(verdict.passed)
            try assertEqual(verdict.score, 4)
            try assertTrue(verdict.honestSummary.contains("白灯"))
            try assertEqual(verdict.nextCameraUpgrade?.filmLUTID, "fuji_classic_chrome")

            // Single-Key Darkroom (`VETO-4`): DeepSeekClient with `omitThinkingPayload = true` omits `"thinking"`!
            let compatibleURL = try qwenConfig.resolveCompatibleChatCompletionsURL()
            let dsConfig = DeepSeekConfiguration(
                baseURL: compatibleURL,
                model: "qwen3.8-max",
                omitThinkingPayload: true
            )
            let dsClient = DeepSeekClient(apiKey: "sk-bailian-test-key-5678", configuration: dsConfig, session: session)
            let ok = try await dsClient.testConnection()
            try assertTrue(ok)
            try assertFalse(capturedHasThinking.get())
            _ = try await dsClient.runAgentToolStep(
                messages: [.user("你好")],
                tools: [],
                enableThinking: false,
                maxTokens: 128
            )
            try assertFalse(capturedHasThinking.get())
        }

        await runner.runAsync("QwenVisionCriticTests.dualBrainControllerOpeningAutoFixAndPostShotCritique") {
            let transport = V52MockTransport()
            await transport.enqueueHandshake()
            let bridge = V52MockBridge()
            let stubCritic = StubDualBrainCritic(
                opening: OpeningSceneDiagnosis(
                    fatalIssues: ["头顶白灯刺眼", "椅背杂乱"],
                    autoCameraFix: AutoCameraFix(zoomFactor: 2.0, evBias: -0.4, filmLUTID: "kodak_portra_400", studioLightMode: .screenRing, studioLightWarmth: .warm, studioLightIntensity: 0.9),
                    openingCue: "手机垫高避开白灯"
                ),
                critique: ShotCriticVerdict(
                    passed: false,
                    score: 5,
                    honestSummary: "表情严肃且头顶偏亮",
                    flaws: ["头顶白灯入镜", "没笑"],
                    nextCameraUpgrade: AutoCameraFix(evBias: -0.6, filmLUTID: "fuji_classic_chrome"),
                    nextCue: "轻笑看镜头"
                )
            )
            let controller = QwenRealtimeSessionController(
                bridge: bridge,
                transportFactory: { transport },
                visionCritic: stubCritic
            )
            let config = QwenRealtimeConfiguration(workspaceID: "llm-dual01", region: .beijing)
            try await controller.startSession(configuration: config, apiKey: "sk-dual-test-key-9999")

            let snap1 = await controller.currentSnapshot
            try assertNotNil(snap1.activeLookLabel)
            try assertTrue(snap1.activeToolToast?.contains("已调好") == true)
            let stats1 = await bridge.stats()
            try assertTrue(stats1.configures.contains { $0.zoom == 2.0 && $0.lut == "kodak_portra_400" })
            try assertTrue(stats1.lights.contains(.screenRing))
            let sent1 = await transport.allSent()
            try assertTrue(sent1.contains { $0.contains("旗舰视觉诊断") && $0.contains("头顶白灯刺眼") })

            // Capture shot -> runs post-shot Vision Critic, writes criticScore/criticIssues, applies upgrade!
            await transport.resetSent()
            await transport.push(#"{"type":"response.created","response":{"id":"r_dual"}}"#)
            await transport.push(#"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"c_dual","name":"capture_shot","arguments":"{\"countdown_from\":0,\"style\":\"candidMotion\"}"}}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r_dual","status":"completed"}}"#)
            await waitUntil {
                let snap = await controller.currentSnapshot
                let sent = await transport.allSent()
                return snap.capturedShots.count == 1 && sent.contains { $0.contains("function_call_output") }
            }

            let snap2 = await controller.currentSnapshot
            try assertEqual(snap2.capturedShots.count, 1)
            try assertEqual(snap2.capturedShots[0].criticScore, 50)
            try assertEqual(snap2.capturedShots[0].criticIssues, ["头顶白灯入镜", "没笑"])
            try assertEqual(snap2.capturedShots[0].verdictPassed, false)
            let sent2 = await transport.allSent()
            try assertTrue(sent2.contains { $0.contains("function_call_output") && $0.contains("表情严肃且头顶偏亮") })
            await controller.stop()
        }

        await runner.runAsync("QwenVisionCriticTests.committedAudioGateResetNonFatalRecoveryAndVerbalSafetyNets") {
            let transport = V52MockTransport()
            await transport.enqueueHandshake()
            let bridge = V52MockBridge()
            let controller = QwenRealtimeSessionController(
                bridge: bridge,
                transportFactory: { transport },
                callbacks: QwenRealtimeCallbacks(onAudioDelta: { _ in true }),
                visionCritic: NoOpVisionCritic()
            )
            let config = QwenRealtimeConfiguration(workspaceID: "llm-safe01", region: .beijing)
            try await controller.startSession(configuration: config, apiKey: "sk-safe-test-key-9999")

            // 1. Server commits audio buffer -> next `sendVideoFrameJPEG` MUST auto-prepend silent audio before image!
            await transport.resetSent()
            await transport.push(#"{"type":"input_audio_buffer.committed","item_id":"aud_1"}"#)
            try await Task.sleep(nanoseconds: 40_000_000)
            let sentImg = await controller.sendVideoFrameJPEG(Data([0xFF, 0xD8, 0xFF, 0xD9]))
            try assertTrue(sentImg)
            let afterCommit = await transport.allSent()
            let audioIdx = afterCommit.firstIndex { $0.contains("input_audio_buffer.append") }
            let imageIdx = afterCommit.firstIndex { $0.contains("input_image_buffer.append") }
            try assertNotNil(audioIdx)
            try assertNotNil(imageIdx)
            try assertTrue(audioIdx! < imageIdx!)

            // 2. Recoverable `append image before append audio` server error MUST NOT kill live session!
            await transport.push(#"{"type":"error","error":{"code":"invalid_request_error","message":"Error append image before append audio."}}"#)
            try await Task.sleep(nanoseconds: 40_000_000)
            let aliveAfterWarn = await controller.isConnected
            let phaseAfterWarn = await controller.currentSnapshot.phase
            try assertTrue(aliveAfterWarn)
            try assertFalse(phaseAfterWarn.isError)

            // 3. Verbal countdown with `tools: 0` MUST deterministically trigger fallback `capture_shot`!
            await transport.push(#"{"type":"response.created","response":{"id":"r_verb_cap"}}"#)
            await transport.push(#"{"type":"response.audio_transcript.done","response_id":"r_verb_cap","transcript":"好，3、2、1！"}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r_verb_cap","status":"completed"}}"#)
            await waitUntil { await bridge.stats().captures == 1 }
            let capturesAfterVerbal = await bridge.stats().captures
            try assertEqual(capturesAfterVerbal, 1)

            // 4. Verbal wrap-up with `tools: 0` (and capturedShots >= 1) MUST deterministically execute `finish_shoot`!
            await transport.push(#"{"type":"response.created","response":{"id":"r_verb_fin"}}"#)
            await transport.push(#"{"type":"response.audio_transcript.done","response_id":"r_verb_fin","transcript":"我这就把精选出来给你！"}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r_verb_fin","status":"completed"}}"#)
            await waitUntil {
                let phase = await controller.currentSnapshot.phase
                let connected = await controller.isConnected
                return phase == .finished && !connected
            }
            let finalPhase = await controller.currentSnapshot.phase
            let finalConnected = await controller.isConnected
            try assertEqual(finalPhase, .finished)
            try assertFalse(finalConnected)
        }

        await runner.runAsync("QwenVisionCriticTests.round2VerbalGuardsCountdownDrainManualBypassAndSavedSync") {
            let transport = V52MockTransport()
            await transport.enqueueHandshake()
            let bridge = V52MockBridge()
            let controller = QwenRealtimeSessionController(
                bridge: bridge,
                transportFactory: { transport },
                callbacks: QwenRealtimeCallbacks(onAudioDelta: { _ in true }),
                visionCritic: NoOpVisionCritic()
            )
            let config = QwenRealtimeConfiguration(workspaceID: "llm-r2test", region: .beijing)
            try await controller.startSession(configuration: config, apiKey: "sk-r2-test-key-9999")

            // 1. Future-tense coaching MUST NOT false-trigger verbal capture or finish!
            await transport.push(#"{"type":"response.created","response":{"id":"r_future1"}}"#)
            await transport.push(#"{"type":"response.audio_transcript.done","response_id":"r_future1","transcript":"先垫高手机，马上给你拍一张！"}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r_future1","status":"completed"}}"#)
            try await Task.sleep(nanoseconds: 80_000_000)
            let capsAfterFuture = await bridge.stats().captures
            try assertEqual(capsAfterFuture, 0)

            // 2. Explicit countdown `3、2、1` while remote audio is playing MUST wait for `notifyPlaybackDrained()` before snapping!
            let audioChunkBase64 = Data(repeating: 1, count: 4800).base64EncodedString()
            await transport.push(#"{"type":"response.created","response":{"id":"r_cd"}}"#)
            await transport.push("{\"type\":\"response.audio.delta\",\"response_id\":\"r_cd\",\"delta\":\"\(audioChunkBase64)\"}")
            await transport.push(#"{"type":"response.audio_transcript.done","response_id":"r_cd","transcript":"好，3、2、1！"}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r_cd","status":"completed"}}"#)
            try await Task.sleep(nanoseconds: 60_000_000)
            let capsBeforeDrain = await bridge.stats().captures
            try assertEqual(capsBeforeDrain, 0)
            await controller.notifyPlaybackDrained()
            await waitUntil { await bridge.stats().captures == 1 }
            let capsAfterDrain = await bridge.stats().captures
            try assertEqual(capsAfterDrain, 1)

            // 3. Future-tense wrap-up phrase MUST NOT end the session!
            await transport.push(#"{"type":"response.created","response":{"id":"r_future_fin"}}"#)
            await transport.push(#"{"type":"response.audio_transcript.done","response_id":"r_future_fin","transcript":"再来最后一张我们就收工！"}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r_future_fin","status":"completed"}}"#)
            try await Task.sleep(nanoseconds: 80_000_000)
            let stillConnected = await controller.isConnected
            try assertTrue(stillConnected)

            // 4. `triggerInstantCapture()` MUST bypass plan `maxAttempts` cap (`VETO-2`, `#426` P0-RT-1)!
            await transport.push(#"{"type":"response.created","response":{"id":"r_plan"}}"#)
            await transport.push(#"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"c_plan","name":"update_shoot_plan","arguments":"{\"mission_goal\":\"一组\",\"shots\":[{\"id\":\"s1\",\"title\":\"主图\",\"direction_note\":\"微笑\",\"attempts\":3}]}"}}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r_plan","status":"completed"}}"#)
            await waitUntil { await controller.currentSnapshot.shootPlan?.activeShot?.hasReachedMaxAttempts == true }
            let reachedMax = await controller.currentSnapshot.shootPlan?.activeShot?.hasReachedMaxAttempts == true
            try assertTrue(reachedMax)
            await controller.triggerInstantCapture()
            await controller.triggerInstantCapture()
            let capsAfterManualBypass = await bridge.stats().captures
            try assertEqual(capsAfterManualBypass, 3)

            // 5. `markShotsSaved(savedIDs:updatedRecipes:)` MUST sync `phAssetLocalID` & edited recipe on controller snapshot (`#425` Blocker #4)!
            let firstShotID = await controller.currentSnapshot.capturedShots[0].shotID
            let editedRecipe = ColorRecipe(styleName: "富士经典", film: FilmAdjustments(lutID: "fuji_classic_chrome"))
            await controller.markShotsSaved(
                savedIDs: [firstShotID: "PH-LOCAL-001"],
                updatedRecipes: [firstShotID: editedRecipe]
            )
            let syncedShot = await controller.currentSnapshot.capturedShots.first { $0.shotID == firstShotID }
            try assertEqual(syncedShot?.phAssetLocalID, "PH-LOCAL-001")
            try assertEqual(syncedShot?.recipe.film.lutID, "fuji_classic_chrome")
            await controller.stop()
        }
    }
}
