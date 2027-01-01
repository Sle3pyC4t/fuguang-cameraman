import CoreGraphics
import Foundation
import FuguangCore
import ImageIO
import UniformTypeIdentifiers

// MARK: - Deterministic Mock TTS Transport & Agent Bridge for V6.0 Route-A Tests

private struct MockQwenTTSTransport: QwenTTSTransport {
    let responder: @Sendable (URLRequest) -> [QwenTTSWireChunk]
    let audioDownloads: [String: (Data, Int)]
    let capturedRequests: AILockedBox<[URLRequest]>

    init(chunks: [QwenTTSWireChunk], audioDownloads: [String: (Data, Int)] = [:], capturedRequests: AILockedBox<[URLRequest]> = AILockedBox([])) {
        self.responder = { _ in chunks }; self.audioDownloads = audioDownloads; self.capturedRequests = capturedRequests
    }
    init(responder: @escaping @Sendable (URLRequest) -> [QwenTTSWireChunk], audioDownloads: [String: (Data, Int)] = [:], capturedRequests: AILockedBox<[URLRequest]> = AILockedBox([])) {
        self.responder = responder; self.audioDownloads = audioDownloads; self.capturedRequests = capturedRequests
    }
    func openStream(for request: URLRequest) -> AsyncThrowingStream<QwenTTSWireChunk, Error> {
        capturedRequests.set(capturedRequests.get() + [request])
        let fixedChunks = responder(request)
        return AsyncThrowingStream { c in for chunk in fixedChunks { c.yield(chunk) }; c.finish() }
    }
    func fetchAudio(from url: URL, timeoutSeconds: Double) async throws -> (Data, Int) { audioDownloads[url.absoluteString] ?? (Data(), 404) }
}

private actor RouteAMockBridge: AgentHardwareBridge {
    var isRearCamera: Bool
    var capabilities: CameraCapabilityProfile
    var observeImage: Data
    var captureImage: Data
    var shouldFailCapture = false
    var expectReplyStub: String?
    private(set) var observeCalls = 0
    private(set) var configureCalls: [(zoom: Double?, ev: Double?, lut: String?)] = []
    private(set) var lightCalls: [StudioLightMode] = []
    private(set) var speakCalls: [(speech: String, expectReply: Bool, waitForReady: Bool, maxWait: Double)] = []
    private(set) var captureCalls: [(countdown: Int, style: AgentCaptureStyle, preSpeech: String?)] = []
    private var shotSeq = 0

    init(
        isRearCamera: Bool = false,
        capabilities: CameraCapabilityProfile = .iPhone16Main,
        observeImage: Data = Data([0xFF, 0xD8, 0xFF, 0xD9]),
        captureImage: Data = Data([0xFF, 0xD8, 0xFF, 0xD9])
    ) {
        self.isRearCamera = isRearCamera
        self.capabilities = capabilities
        self.observeImage = observeImage
        self.captureImage = captureImage
    }

    func setLens(isRear: Bool, capabilities: CameraCapabilityProfile) { self.isRearCamera = isRear; self.capabilities = capabilities }
    func setFailCapture(_ fail: Bool) { self.shouldFailCapture = fail }
    func setExpectReplyStub(_ text: String?) { self.expectReplyStub = text }
    func currentShootingContext() async -> (actuator: ActuatorMode, role: ShootingRole, policy: EnvironmentPolicy, isRearCamera: Bool) {
        (.stationaryProp(orientationDegrees: 0), .soloPropped, .privateStudio, isRearCamera)
    }
    func currentTelemetryAndCapabilities() async -> (CameraTelemetry, CameraCapabilityProfile) { (.neutral, capabilities) }
    func observeScene(highRes: Bool) async throws -> (jpegData: Data, telemetry: CameraTelemetry, actuator: ActuatorMode) {
        observeCalls += 1
        return (observeImage, .neutral, .stationaryProp(orientationDegrees: 0))
    }
    func scanEnvironment(whileActingSpeech: String?) async throws -> [AgentScanKeyframe] { [] }
    func moveCamera(yawDeltaDeg: Double, pitchDeltaDeg: Double, whileActingSpeech: String?) async throws -> AgentMoveResult {
        AgentMoveResult(movedByGimbal: false, actualYawDeg: 0, actualPitchDeg: 0, jpegData: observeImage)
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
        speakCalls.append((speech, expectReply, waitForReady, maxWaitSeconds))
        let heard: String? = waitForReady ? "好了" : (expectReply ? expectReplyStub : nil)
        return AgentSpeakResult(
            heardReply: heard,
            triggerReason: waitForReady ? "visual_settle" : nil,
            latestFrameJPEG: waitForReady ? observeImage : nil
        )
    }

    func captureShot(planShotID: String?, preSpeech: String?, countdownFrom: Int, style: AgentCaptureStyle, saveRAW: Bool) async throws -> AgentCaptureOutcome {
        if shouldFailCapture {
            throw DeepSeekError.networkError("camera_busy")
        }
        shotSeq += 1
        captureCalls.append((countdownFrom, style, preSpeech))
        let shot = CapturedAgentShot(shotID: "v60_shot_\(shotSeq)", planShotID: planShotID)
        return AgentCaptureOutcome(shot: shot, inspectionJPEG: captureImage)
    }

    func playImmediatePostShutterComfort() async {}
    func interruptSpeechAndWait() async {}
    func onSnapshotUpdated(_ snapshot: AgentSessionSnapshot) async {}
}

private actor RouteAScriptedClient: DeepSeekClientProtocol {
    typealias StepHandler = @Sendable (Int, [AgentWireMessage], [AgentToolDefinition], Bool) async throws -> AgentModelTurn
    private let handler: StepHandler
    private var step = 0
    private(set) var capturedMessages: [[AgentWireMessage]] = []

    init(handler: @escaping StepHandler) { self.handler = handler }

    func runAgentToolStep(
        messages: [AgentWireMessage],
        tools: [AgentToolDefinition],
        enableThinking: Bool,
        maxTokens: Int
    ) async throws -> AgentModelTurn {
        let idx = step
        step += 1
        capturedMessages.append(messages)
        return try await handler(idx, messages, tools, enableThinking)
    }

    func analyzeViewfinder(imageData: Data, telemetry: CameraTelemetry, capabilities: CameraCapabilityProfile, userIntent: String?, sessionContext: DirectorSessionSnapshot?, isVerificationPass: Bool, selectedSubject: UserSubjectSelection?) async throws -> DirectorDecision { DirectorDecision(sceneType: "test", compositionScore: 80, tip: "") }
    func generateColorRecipe(imageData: Data, telemetry: CameraTelemetry?, userIntent: String?, enableThinking: Bool) async throws -> ColorRecipe { .identity }
    func refineColorRecipe(currentRecipe: ColorRecipe, conversationHistory: [ChatTurnDTO], userIntent: String, enableThinking: Bool) async throws -> ColorRecipe { currentRecipe }
    func selectBestBurstShot(images: [Data], userIntent: String?) async throws -> BurstSelectionResult { BurstSelectionResult(bestIndex: 0, summary: "", rankings: []) }
    func generateMasterContactSheet(imageData: Data, telemetry: CameraTelemetry, masks: [String], baseRecipe: ColorRecipe) async throws -> MasterContactSheetResult { MasterContactSheetResult(variants: []) }
    func extractFilmDNA(referenceImageData: Data) async throws -> FilmDNARecipe { FilmDNARecipe() }
    func testConnection() async throws -> Bool { true }
}

// MARK: - V6.0 Route-A Bailian Multimodal Agent & Qwen3-TTS Suite

public enum BailianAgentRouteATestSuite {
    public static func runAll(_ runner: inout TestRunner) async {

        // 1. QwenTTSClient SSE 24kHz PCM streaming + WAV header stripping + legacy voice migration + probeTTS
        await runner.runAsync("RouteATests.qwenTTSClientSSEStreamingWAVStripFallbackAndProbe") {
            let config = QwenRealtimeConfiguration(workspaceID: "llm-tts01", region: .singapore, voice: "Tina")
            try assertEqual(QwenRealtimeConfiguration.normalizedTTSVoice("Tina"), "Cherry")
            try assertEqual(QwenRealtimeConfiguration.normalizedTTSVoice("longanlingxin"), "Cherry")
            try assertEqual(QwenRealtimeConfiguration.normalizedTTSVoice("Serena"), "Serena")
            let ttsURL = try config.resolveTTSGenerationURL()
            try assertEqual(
                ttsURL.absoluteString,
                "https://llm-tts01.ap-southeast-1.maas.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation"
            )

            // Build synthetic 44-byte WAV header + 8 bytes of PCM payload
            var wavHeader = Data("RIFF".utf8)
            wavHeader.append(contentsOf: [0x2C, 0x00, 0x00, 0x00])
            wavHeader.append(Data("WAVEfmt ".utf8))
            wavHeader.append(contentsOf: [0x10, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00])
            wavHeader.append(contentsOf: [0xC0, 0x5D, 0x00, 0x00, 0x80, 0xBB, 0x00, 0x00, 0x02, 0x00, 0x10, 0x00])
            wavHeader.append(Data("data".utf8))
            wavHeader.append(contentsOf: [0x08, 0x00, 0x00, 0x00])
            let pcm1 = Data([0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80])
            let pcm2 = Data([0x01, 0x02, 0x03, 0x04])
            let chunk1B64 = (wavHeader + pcm1).base64EncodedString()
            let chunk2B64 = pcm2.base64EncodedString()

            let captured = AILockedBox<[URLRequest]>([])
            let sseTransport = MockQwenTTSTransport(
                chunks: [
                    .response(statusCode: 200, contentType: "text/event-stream"),
                    .line("data: {\"output\":{\"audio\":{\"data\":\"\(chunk1B64)\"}}}"),
                    .line("data: {\"output\":{\"audio\":{\"data\":\"\(chunk2B64)\"}}}"),
                    .line("data: [DONE]")
                ],
                capturedRequests: captured
            )
            let client = QwenTTSClient(transport: sseTransport)
            var received: [Data] = []
            for try await chunk in client.streamSpeechPCM24k(text: "微侧身看光", configuration: config, apiKey: "sk-tts-secret-1234") {
                received.append(chunk)
            }
            try assertEqual(received, [pcm1, pcm2])

            let req = try assertNotNil(captured.get().first)
            try assertEqual(req.value(forHTTPHeaderField: "X-DashScope-SSE"), "enable")
            try assertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-tts-secret-1234")
            let bodyJSON = try JSONDecoder().decode(AgentJSONValue.self, from: try assertNotNil(req.httpBody))
            try assertEqual(bodyJSON["model"]?.stringValue, "qwen3-tts-flash")
            try assertEqual(bodyJSON["input"]?["voice"]?.stringValue, "Cherry")
            try assertEqual(bodyJSON["input"]?["language_type"]?.stringValue, "Chinese")
            try assertNil(bodyJSON["parameters"]?["language_type"])
            try assertEqual(bodyJSON["parameters"]?["sample_rate"]?.intValue, 24_000)

            // HTTP 400 rejecting `parameters` MUST retry once with minimal official payload (`input.language_type` only) and cache!
            let fallbackReqs = AILockedBox<[URLRequest]>([])
            let http400Transport = MockQwenTTSTransport(
                responder: { request in
                    let hasParams = (try? JSONDecoder().decode(AgentJSONValue.self, from: request.httpBody ?? Data()))?["parameters"] != nil
                    if hasParams {
                        return [
                            .response(statusCode: 400, contentType: "application/json"),
                            .line("{\"code\":\"InvalidParameter\",\"message\":\"parameters not supported\"}")
                        ]
                    }
                    return [
                        .response(statusCode: 200, contentType: "text/event-stream"),
                        .line("data: {\"output\":{\"audio\":{\"data\":\"\(chunk1B64)\"}}}"),
                        .line("data: [DONE]")
                    ]
                },
                capturedRequests: fallbackReqs
            )
            let retryClient = QwenTTSClient(transport: http400Transport)
            var retriedPCM: [Data] = []
            for try await chunk in retryClient.streamSpeechPCM24k(text: "好，拍了", configuration: config, apiKey: "sk-tts-secret-1234") {
                retriedPCM.append(chunk)
            }
            try assertEqual(retriedPCM, [pcm1])
            try assertEqual(fallbackReqs.get().count, 2)
            let secondBody = try JSONDecoder().decode(AgentJSONValue.self, from: try assertNotNil(fallbackReqs.get()[1].httpBody))
            try assertNil(secondBody["parameters"])
            try assertEqual(secondBody["input"]?["language_type"]?.stringValue, "Chinese")

            // Non-SSE JSON `output.audio.url` fallback + `probeTTS` latency
            let fallbackURL = "https://cdn.example.local/audio_24k.wav"
            let urlTransport = MockQwenTTSTransport(
                chunks: [
                    .response(statusCode: 200, contentType: "application/json"),
                    .line("{\"output\":{\"audio\":{\"url\":\"\(fallbackURL)\"}}}")
                ],
                audioDownloads: [fallbackURL: (wavHeader + pcm1, 200)]
            )
            let urlClient = QwenTTSClient(transport: urlTransport)
            var urlChunks: [Data] = []
            for try await chunk in urlClient.streamSpeechPCM24k(text: "测试降级", configuration: config, apiKey: "sk-tts-secret-1234") {
                urlChunks.append(chunk)
            }
            try assertEqual(urlChunks, [pcm1])
            let probeMs = try await urlClient.probeTTS(configuration: config, apiKey: "sk-tts-secret-1234")
            try assertTrue(probeMs >= 0)
        }

        // 2. DeepSeekClient Bailian `enable_thinking: false` + `qwen3-vl-plus -> qwen-vl-max` fallback + HTTP 400 retry + probe + agentFast <= 40KB
        await runner.runAsync("RouteATests.deepSeekClientBailianFallbackEnableThinkingProbeAndAgentFastCompression") {
            let host = "mock-v60-\(UUID().uuidString.prefix(8).lowercased()).local"
            let requestedModels = AILockedBox<[String]>([])
            let sawThinkingKey = AILockedBox<Bool>(false)
            let sawEnableThinkingFalse = AILockedBox<Bool>(false)

            AIMockHandlerRegistry.shared.register(host: host) { request, body in
                let parsed = try JSONDecoder().decode(AgentJSONValue.self, from: body)
                let model = parsed["model"]?.stringValue ?? ""
                requestedModels.set(requestedModels.get() + [model])
                if parsed["thinking"] != nil { sawThinkingKey.set(true) }
                if parsed["enable_thinking"]?.boolValue == false { sawEnableThinkingFalse.set(true) }

                // Simulate `qwen3-vl-plus` 404 -> falls back to `qwen-vl-max`
                if model == "qwen3-vl-plus" {
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (resp, Data(#"{"error":{"message":"model not enabled"}}"#.utf8))
                }
                // Simulate `qwen-vl-max` rejecting `enable_thinking` once with HTTP 400 -> retries cleanly without it!
                if model == "qwen-vl-max" && parsed["enable_thinking"] != nil {
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (resp, Data(#"{"error":{"message":"unknown parameter enable_thinking"}}"#.utf8))
                }
                let okJSON = """
                {
                  "id": "chatcmpl-v60",
                  "model": "\(model)",
                  "choices": [{
                    "index": 0,
                    "finish_reason": "stop",
                    "message": { "role": "assistant", "content": "{\\"ok\\":true}" }
                  }]
                }
                """
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(okJSON.utf8))
            }
            defer { AIMockHandlerRegistry.shared.unregister(host: host) }

            let sessionCfg = URLSessionConfiguration.ephemeral
            sessionCfg.protocolClasses = [AIMockURLProtocol.self]
            let bailianURL = URL(string: "https://\(host)/compatible-mode/v1")!
            let config = DeepSeekConfiguration(
                baseURL: bailianURL,
                model: "qwen3-vl-plus",
                omitThinkingPayload: true,
                enableThinkingOverride: false,
                fallbackModels: ["qwen3-vl-plus", "qwen-vl-max", "qwen3.8-max"]
            )
            let client = DeepSeekClient(apiKey: "sk-bailian-v60-1234", configuration: config, session: URLSession(configuration: sessionCfg))

            let probe = try await client.probeMultimodalAgentConnection(timeoutSeconds: 5.0)
            try assertEqual(probe.model, "qwen-vl-max")
            try assertTrue(probe.latencyMs >= 1)
            try assertFalse(sawThinkingKey.get())
            try assertTrue(sawEnableThinkingFalse.get())

            // Subsequent `runAgentToolStep` hits cached `qwen-vl-max` directly (skipping 404 `qwen3-vl-plus`)!
            _ = try await client.runAgentToolStep(
                messages: [.user("测试")],
                tools: AgentPromptBuilder.allToolDefinitions,
                enableThinking: false,
                maxTokens: 256
            )
            try assertEqual(requestedModels.get(), ["qwen3-vl-plus", "qwen-vl-max", "qwen-vl-max", "qwen-vl-max", "qwen-vl-max"])

            // Verify `ImageEncodingPreset.agentFast` compresses a real >100KB high-detail 1280x960 image strictly <= 40KB!
            let largeRawPhoto = try Self.makeHighDetailJPEG(width: 1280, height: 960)
            try assertGreaterThan(largeRawPhoto.count, 100_000)
            let encoded = try ImageEncoder.encode(imageData: largeRawPhoto, preset: .agentFast)
            try assertLessThan(encoded.jpegData.count, 40_001)
            try assertTrue(max(encoded.width, encoded.height) <= 448)
        }

        // 3. Complete Route-A multi-turn shoot: Turn-1 pre-seeded 25KB frame, parallel tools, 0ms candid, honest criticScore/issues,
        //    front-camera no-2x rule, triggerUserInstantCapture, preserveSessionState, markShotsSaved, notifyCameraContextChanged!
        await runner.runAsync("RouteATests.endToEndPureFunctionCallingShootLifecycleAndFrontNo2xRule") {
            let largePNG = try AITestHelpers.makeSyntheticPNGData(width: 1280, height: 960)
            let frontOnlyCaps = CameraCapabilityProfile(
                deviceClass: "iPhone16,1-Front",
                availableZoomFactors: [1.0],
                minISO: 34, maxISO: 3200,
                minShutterSeconds: 0.0001, maxShutterSeconds: 0.5,
                supportsVariableAperture: false, supportedApertureStops: [],
                fixedAperture: 1.9, supportsProRAW: false
            )
            let bridge = RouteAMockBridge(isRearCamera: false, capabilities: frontOnlyCaps, observeImage: largePNG, captureImage: largePNG)

            let client = RouteAScriptedClient { step, messages, tools, _ in
                let toolNames = Set(tools.map(\.name))
                switch step {
                case 0:
                    // V6.3: Before capture, `mark_shot_verdict` & stationary-propped `move_camera`/`scan_environment` MUST be excluded!
                    try assertFalse(toolNames.contains("mark_shot_verdict"))
                    try assertFalse(toolNames.contains("move_camera"))
                    try assertFalse(toolNames.contains("scan_environment"))
                    // Turn 1 MUST ALREADY include the pre-seeded compact live frame + front-camera NO-2x hard constraint!
                    let openingText = messages[1].textContent
                    try assertTrue(openingText.contains("首帧实时画面已附在下方"))
                    try assertTrue(openingText.contains("不支持 2 倍变焦"))
                    try assertEqual(messages[1].imagePartCount, 1)
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "t1_plan", name: "update_shoot_plan", arguments: [
                            "mission_goal": "暖调自拍",
                            "shots": .array([.object(["id": "s1", "title": "侧光微笑", "direction_note": "身子微侧看光"])])
                        ]),
                        AgentWireToolCall(id: "t1_cfg", name: "configure_camera", arguments: ["film_lut_id": "kodak_portra_400", "ev_bias": -0.3]),
                        AgentWireToolCall(id: "t1_spk", name: "speak_and_direct", arguments: ["speech": "头顶白灯太刺眼，手机垫高一点。", "wait_for_ready": true])
                    ])
                case 1:
                    // 0ms instant candid capture (`countdown_from: 0`, `pre_speech: nil`)
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "t2_cap", name: "capture_shot", arguments: ["plan_shot_id": "s1", "countdown_from": 0, "style": "candidMotion"])
                    ])
                case 2:
                    // V6.3: Un-verdicted shot exists -> `mark_shot_verdict` MUST be offered now!
                    try assertTrue(toolNames.contains("mark_shot_verdict"))
                    // Honest visual critique populating `criticScore` (40) & `criticIssues` (no trailing speak -> auto-listens 2.2s!)
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "t3_ver", name: "mark_shot_verdict", arguments: [
                            "shot_id": "v60_shot_1", "passed": false, "score": 4,
                            "issues": .array(["头顶白灯刺眼", "没笑略严肃"]),
                            "critique": "头顶白灯入镜且表情偏严肃",
                            "spoken_feedback": "关掉顶灯，轻笑再来一张！"
                        ]),
                        AgentWireToolCall(id: "t3_cfg2", name: "configure_camera", arguments: ["film_lut_id": "fuji_classic_chrome"])
                    ])
                case 3:
                    // V6.3: All shots verdicted -> `mark_shot_verdict` excluded again!
                    try assertFalse(toolNames.contains("mark_shot_verdict"))
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "t4_cap2", name: "capture_shot", arguments: ["plan_shot_id": "s1", "countdown_from": 0, "style": "candidMotion"])
                    ])
                case 4:
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "t5_ver2", name: "mark_shot_verdict", arguments: [
                            "shot_id": "v60_shot_2", "passed": true, "score": 9,
                            "issues": .array([]),
                            "critique": "神态自然干净",
                            "spoken_feedback": "这张松弛感稳了！"
                        ])
                    ])
                case 5:
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "t6_fin", name: "finish_shoot", arguments: [
                            "summary_speech": "收工，挑出最出彩的一张给你！",
                            "top_shot_ids": .array(["v60_shot_2"])
                        ])
                    ])
                default:
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "t_done_\(step)", name: "finish_shoot", arguments: [
                            "summary_speech": "补拍完成！",
                            "top_shot_ids": .array(["v60_shot_2"])
                        ])
                    ])
                }
            }

            let runtime = FuguangAgentRuntime(client: client, bridge: bridge, config: FuguangAgentConfig(errorRetryDelayNanoseconds: 0))
            await runtime.startSessionAndWait(initialGoal: "自然人像")

            try assertTrue(AgentPromptBuilder.systemPrompt.contains("没有顶灯"))
            let allSpeakCalls = await bridge.speakCalls
            let critiqueSpeak = try assertNotNil(allSpeakCalls.first { $0.speech == "关掉顶灯，轻笑再来一张！" })
            try assertFalse(critiqueSpeak.expectReply)
            try assertEqual(critiqueSpeak.maxWait, 0)

            let snap = await runtime.currentSnapshot
            try assertEqual(snap.phase, .finished)
            try assertEqual(snap.capturedShots.count, 2)
            try assertEqual(snap.capturedShots[0].criticScore, 40)
            try assertEqual(snap.capturedShots[0].criticIssues, ["头顶白灯刺眼", "没笑略严肃"])
            try assertEqual(snap.capturedShots[1].criticScore, 90)
            try assertEqual(snap.activeLookLabel, "富士经典")
            try assertEqual(snap.activeToolToast, "✨ 已调好：富士经典")

            let captures = await bridge.captureCalls
            try assertEqual(captures.count, 2)
            try assertEqual(captures[0].countdown, 0)
            try assertNil(captures[0].preSpeech)

            // `markShotsSaved` persists `phAssetLocalID` & edited Quick Film Look recipe across `preserveSessionState: true`!
            let editedRecipe = ColorRecipe(styleName: "理光街拍", film: FilmAdjustments(lutID: "ricoh_positive"))
            await runtime.markShotsSaved(savedIDs: ["v60_shot_2": "PH-V60-002"], updatedRecipes: ["v60_shot_2": editedRecipe])
            await runtime.startSessionAndWait(initialGoal: "再来一张", preserveSessionState: true)
            let preserved = await runtime.currentSnapshot
            try assertEqual(preserved.capturedShots.count, 2)
            try assertEqual(preserved.shot(withID: "v60_shot_2")?.phAssetLocalID, "PH-V60-002")
            try assertEqual(preserved.shot(withID: "v60_shot_2")?.recipe.film.lutID, "ricoh_positive")

            // `triggerUserInstantCapture()` captures single-frame `.stillCountdown` (~0.5s, NOT 3-frame burst) and feeds ~25KB photo back!
            await runtime.triggerUserInstantCapture()
            await runtime.waitUntilRunCompletes()
            let afterManual = await runtime.currentSnapshot
            try assertEqual(afterManual.capturedShots.count, 3)
            let lastCap = await bridge.captureCalls.last
            let manualCap = try assertNotNil(lastCap)
            try assertEqual(manualCap.style, .stillCountdown)
            try assertFalse(manualCap.style.isMultiFrameBurst)
            try assertEqual(manualCap.countdown, 0)

            // `notifyCameraContextChanged()` updates rear-camera context & removes front-only no-2x rule!
            await bridge.setLens(isRear: true, capabilities: .iPhone16Main)
            await runtime.notifyCameraContextChanged()
            await runtime.waitUntilRunCompletes()
            let rearSnap = await runtime.currentSnapshot
            try assertTrue(rearSnap.isRearCameraBlindMode)
        }

        // 4. Round-2 Regression Guards (`#467`–`#473`): HTTP 403 fallback, fresh-frame barge-in,
        //    instant-capture error -> `.paused`, 2 empty text-only turns -> `.paused`, aligned prompt schemas!
        await runner.runAsync("RouteATests.round2HTTP403FallbackFreshFrameBargeInInstantCaptureErrorAndEmptyPause") {
            // 4a. DeepSeekClient HTTP 403 (unpurchased model) advances cleanly to fallback model
            let host = "mock-r2-403-\(UUID().uuidString.prefix(8).lowercased()).local"
            let models403 = AILockedBox<[String]>([])
            AIMockHandlerRegistry.shared.register(host: host) { request, body in
                let parsed = try JSONDecoder().decode(AgentJSONValue.self, from: body)
                let model = parsed["model"]?.stringValue ?? ""
                models403.set(models403.get() + [model])
                if model == "qwen3-vl-plus" {
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (resp, Data(#"{"error":{"message":"AccessDenied.Unpurchased"}}"#.utf8))
                }
                let okJSON = #"{"id":"c403","model":"qwen-vl-max","choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":"{\"ok\":true}"}}]}"#
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(okJSON.utf8))
            }
            defer { AIMockHandlerRegistry.shared.unregister(host: host) }

            let sessionCfg = URLSessionConfiguration.ephemeral
            sessionCfg.protocolClasses = [AIMockURLProtocol.self]
            let ds403 = DeepSeekClient(
                apiKey: "sk-bailian-403-1234",
                configuration: DeepSeekConfiguration(
                    baseURL: URL(string: "https://\(host)/compatible-mode/v1")!,
                    model: "qwen3-vl-plus",
                    omitThinkingPayload: true,
                    enableThinkingOverride: false,
                    fallbackModels: ["qwen3-vl-plus", "qwen-vl-max"]
                ),
                session: URLSession(configuration: sessionCfg)
            )
            let probe = try await ds403.probeMultimodalAgentConnection(timeoutSeconds: 4.0)
            try assertEqual(probe.model, "qwen-vl-max")
            try assertEqual(models403.get(), ["qwen3-vl-plus", "qwen-vl-max"])

            // 4b. 2 text-only turns while `capturedShots.isEmpty` pauses cleanly (NO empty Summary `.finished`!)
            let emptyBridge = RouteAMockBridge()
            let textOnlyClient = RouteAScriptedClient { _, _, _, _ in
                AgentModelTurn(assistantText: "请靠近一点光线更好", toolCalls: [])
            }
            let emptyRuntime = FuguangAgentRuntime(client: textOnlyClient, bridge: emptyBridge, config: FuguangAgentConfig(errorRetryDelayNanoseconds: 0))
            await emptyRuntime.startSessionAndWait(initialGoal: "测空文字")
            let emptySnap = await emptyRuntime.currentSnapshot
            try assertEqual(emptySnap.phase, .paused)
            try assertTrue(emptySnap.capturedShots.isEmpty)

            // 4c. Barge-in (`injectUserUtterance`) attaches a fresh 448px frame alongside `[用户插话/指令]`!
            let sawBargeFrame = AILockedBox<Bool>(false)
            let bargeBridge = RouteAMockBridge()
            let bargeClient = RouteAScriptedClient { step, messages, _, _ in
                if step == 0 {
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "b_fin0", name: "finish_shoot", arguments: ["summary_speech": "暂停", "top_shot_ids": .array([])])
                    ])
                }
                if let lastUser = messages.last(where: { $0.role == .user }),
                   lastUser.textContent.contains("好了，继续"),
                   lastUser.imagePartCount == 1 {
                    sawBargeFrame.set(true)
                }
                return AgentModelTurn(toolCalls: [
                    AgentWireToolCall(id: "b_fin1", name: "finish_shoot", arguments: ["summary_speech": "收工", "top_shot_ids": .array([])])
                ])
            }
            let bargeRuntime = FuguangAgentRuntime(client: bargeClient, bridge: bargeBridge, config: FuguangAgentConfig(errorRetryDelayNanoseconds: 0))
            await bargeRuntime.startSessionAndWait(initialGoal: "插话附帧")
            await bargeRuntime.injectUserUtterance("好了，继续")
            await bargeRuntime.waitUntilRunCompletes()
            try assertTrue(sawBargeFrame.get())

            // 4d. `triggerUserInstantCapture()` failure transitions to `.paused` (never stuck `.listening`!)
            await bargeBridge.setFailCapture(true)
            await bargeRuntime.triggerUserInstantCapture()
            let failedSnap = await bargeRuntime.currentSnapshot
            try assertEqual(failedSnap.phase, .paused)
            try assertEqual(failedSnap.latestSubtitle, "刚才没拍上，点继续再试一次")

            // 4e. Tool schema verbosity & 448px alignment (`#469` P1-UX-3, `#489` V6.1)
            let speakProps = AgentPromptBuilder.toolDefinition(for: .speakAndDirect).function.parameters["properties"]
            try assertTrue(speakProps?["speech"]?["description"]?.stringValue?.contains("6–18 字") == true)
            try assertTrue(speakProps?["max_wait_seconds"]?["description"]?.stringValue?.contains("4.0") == true)
            try assertTrue(AgentPromptBuilder.toolDefinition(for: .observeScene).function.description.contains("448px"))
        }

        // 5. V6.1 Real-Device Fixes (`#489`): duplicate `mark_shot_verdict` guard, default `visualHighWatermark = 3`
        //    compaction + decisive `wait_for_ready` prompt, and `QwenTTSClient` `finish_reason: "stop"` immediate exit!
        await runner.runAsync("RouteATests.v61DuplicateVerdictGuardWatermark3CompactionAndTTSFinishStopExit") {
            // 5a. Duplicate `mark_shot_verdict` MUST block re-verdicting & re-speaking + default watermark 3/2 folds at 3rd frame
            let bridge = RouteAMockBridge()
            let defaultCfg = FuguangAgentConfig()
            try assertEqual(defaultCfg.visualHighWatermark, 3)
            try assertEqual(defaultCfg.visualFoldBatchSize, 2)

            let sawDecisivePrompt = AILockedBox<Bool>(false)
            let client = RouteAScriptedClient { step, messages, _, _ in
                switch step {
                case 0:
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "v61_s1", name: "speak_and_direct", arguments: ["speech": "把手机垫高一点，侧身看窗光", "wait_for_ready": true])
                    ])
                case 1:
                    // Consecutive duplicate `speak_and_direct(wait_for_ready: true)` MUST be blocked immediately (`#515`)!
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "v61_s1_dup", name: "speak_and_direct", arguments: ["speech": "把手机垫高一点，侧身看窗光！", "wait_for_ready": true])
                    ])
                case 2:
                    // Second distinct direction without capture MUST emit `anti_loop_warning`!
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "v61_s2", name: "speak_and_direct", arguments: ["speech": "手搭杯沿微低头看镜头", "wait_for_ready": false])
                    ])
                case 3:
                    if messages.contains(where: { $0.textContent.contains("直接调用 capture_shot(countdown_from: 0) 瞬拍") }) {
                        sawDecisivePrompt.set(true)
                    }
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "v61_cap", name: "capture_shot", arguments: ["countdown_from": 0, "style": "candidMotion"])
                    ])
                case 4:
                    // V6.2: Parallel `mark_shot_verdict(spoken_feedback: X)` + `speak_and_direct(speech: X, wait_for_ready: true)`
                    // MUST play TTS for X EXACTLY ONCE and still run `wait_for_ready` (`#513`)!
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "v61_v1", name: "mark_shot_verdict", arguments: [
                            "shot_id": "v60_shot_1", "passed": true, "score": 9,
                            "critique": "自然通透", "spoken_feedback": "关顶灯，手搭桌沿，下巴微前探再轻压"
                        ]),
                        AgentWireToolCall(id: "v62_s_dup_wait", name: "speak_and_direct", arguments: [
                            "speech": "关顶灯，手搭桌沿，下巴微前探再轻压", "wait_for_ready": true
                        ])
                    ])
                case 5:
                    // Model erroneously attempts to call `mark_shot_verdict` AGAIN on the exact same `v60_shot_1`!
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "v61_v2_dup", name: "mark_shot_verdict", arguments: [
                            "shot_id": "v60_shot_1", "passed": false, "score": 3,
                            "critique": "重复误评", "spoken_feedback": "不该再播报第二次！"
                        ])
                    ])
                default:
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "v61_fin", name: "finish_shoot", arguments: [
                            "summary_speech": "收工！", "top_shot_ids": .array(["v60_shot_1"])
                        ])
                    ])
                }
            }

            let runtime = FuguangAgentRuntime(client: client, bridge: bridge, config: FuguangAgentConfig(errorRetryDelayNanoseconds: 0))
            await runtime.startSessionAndWait(initialGoal: "V6.1 实测防重复")

            try assertTrue(sawDecisivePrompt.get())
            let snap = await runtime.currentSnapshot
            try assertEqual(snap.capturedShots.count, 1)
            try assertEqual(snap.capturedShots[0].verdictPassed, true)
            try assertEqual(snap.capturedShots[0].criticScore, 90)
            let speakRecords = await bridge.speakCalls
            let speaks = speakRecords.map(\.speech)
            try assertEqual(speaks.filter { $0 == "关顶灯，手搭桌沿，下巴微前探再轻压" }.count, 1)
            try assertTrue(speakRecords.contains { $0.speech.isEmpty && $0.waitForReady })
            try assertFalse(speaks.contains("不该再播报第二次！"))
            try assertEqual(speaks.filter { $0.contains("垫高一点") }.count, 1)

            let msgs = await runtime.conversationMessages
            let dupSpeakMsg = try assertNotNil(msgs.first(where: { $0.toolCallID == "v61_s1_dup" }))
            try assertTrue(dupSpeakMsg.textContent.contains("\"duplicate_speech_blocked\":true"))
            let warnSpeakMsg = try assertNotNil(msgs.first(where: { $0.toolCallID == "v61_s2" }))
            try assertTrue(warnSpeakMsg.textContent.contains("anti_loop_warning"))
            let firstVerdictMsg = try assertNotNil(msgs.first(where: { $0.toolCallID == "v61_v1" }))
            try assertTrue(firstVerdictMsg.textContent.contains("next_action"))
            let dupVerdictMsg = try assertNotNil(msgs.first(where: { $0.toolCallID == "v61_v2_dup" }))
            try assertTrue(dupVerdictMsg.textContent.contains("\"already_verdicted\":true"))
            // Watermark 3/2 folded oldest 2 of first 3 visuals, then v62_s_dup_wait attached frame #4 -> 2 live + 2 archived!
            try assertEqual(msgs.filter { $0.imagePartCount > 0 }.count, 2)
            try assertEqual(msgs.filter { $0.textContent.contains("[历史视觉帧 #") }.count, 2)

            // 5b. `QwenTTSClient` exits immediately on `finish_reason: "stop"` even if server hangs before TCP EOF!
            struct HangingTailTTSTransport: QwenTTSTransport {
                let b64Chunk: String
                func openStream(for request: URLRequest) -> AsyncThrowingStream<QwenTTSWireChunk, Error> {
                    let payload = b64Chunk
                    return AsyncThrowingStream { continuation in
                        continuation.yield(.response(statusCode: 200, contentType: "text/event-stream"))
                        continuation.yield(.line("data: {\"output\":{\"finish_reason\":\"stop\",\"audio\":{\"data\":\"\(payload)\"}}}"))
                        // Intentionally DO NOT call `continuation.finish()` — simulates hanging DashScope TCP EOF tail!
                    }
                }
                func fetchAudio(from url: URL, timeoutSeconds: Double) async throws -> (Data, Int) { (Data(), 404) }
            }

            let pcmBytes = Data([0x11, 0x22, 0x33, 0x44])
            let ttsConfig = QwenRealtimeConfiguration(workspaceID: "llm-v61", region: .singapore)
            let ttsClient = QwenTTSClient(transport: HangingTailTTSTransport(b64Chunk: pcmBytes.base64EncodedString()))
            let t0 = CFAbsoluteTimeGetCurrent()
            var collected: [Data] = []
            for try await chunk in ttsClient.streamSpeechPCM24k(text: "稳了", configuration: ttsConfig, apiKey: "sk-v61-tts-1234", timeoutSeconds: 5.0) {
                collected.append(chunk)
            }
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            try assertEqual(collected, [pcmBytes])
            try assertLessThan(elapsedMs, 500.0)
        }
    }

    private static func makeHighDetailJPEG(width: Int, height: Int) throws -> Data {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                let r = (x * 255 / max(1, width)) ^ ((y / 8) * 19 & 0x3F)
                let g = (y * 255 / max(1, height)) ^ ((x / 8) * 23 & 0x3F)
                let b = ((x + y) * 127 / max(1, width + height)) ^ (((x / 12) + (y / 12)) * 29 & 0x3F)
                pixels[idx] = UInt8(r & 0xFF)
                pixels[idx + 1] = UInt8(g & 0xFF)
                pixels[idx + 2] = UInt8(b & 0xFF)
                pixels[idx + 3] = 255
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let out = NSMutableData()
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cgImage = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ),
              let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw TestAssertionFailure("Failed to create synthetic JPEG")
        }
        CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw TestAssertionFailure("Failed to finalize JPEG") }
        return out as Data
    }
}
