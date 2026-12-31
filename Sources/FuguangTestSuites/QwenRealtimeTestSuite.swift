import Foundation
import FuguangCore

// MARK: - Deterministic Mock Realtime Transport & Bridge

private actor MockQwenTransport: QwenRealtimeTransport {
    private var incomingQueue: [String] = []
    private var waiters: [CheckedContinuation<String, Error>] = []
    private var isClosed = false
    private var closeError: Error?

    private(set) var connectedURL: URL?
    private(set) var connectedHeaders: [String: String] = [:]
    private(set) var sentMessages: [String] = []
    private(set) var closeCount: Int = 0

    func connect(url: URL, headers: [String: String]) async throws {
        connectedURL = url
        connectedHeaders = headers
        isClosed = false
    }

    func send(text: String) async throws {
        if isClosed { throw QwenRealtimeError.transportClosed(reason: "mock_closed") }
        sentMessages.append(text)
    }

    func receive() async throws -> String {
        if !incomingQueue.isEmpty {
            return incomingQueue.removeFirst()
        }
        if isClosed {
            throw closeError ?? QwenRealtimeError.transportClosed(reason: "eof")
        }
        return try await withCheckedThrowingContinuation { cont in
            waiters.append(cont)
        }
    }

    func close(code: URLSessionWebSocketTask.CloseCode, reason: String?) async {
        closeCount += 1
        isClosed = true
        let err = closeError ?? QwenRealtimeError.transportClosed(reason: reason ?? "closed")
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(throwing: err)
        }
    }

    func enqueueServerEvent(_ json: String) {
        if !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            waiter.resume(returning: json)
        } else {
            incomingQueue.append(json)
        }
    }

    func sentEvents() -> [String] { sentMessages }
    func headers() -> [String: String] { connectedHeaders }
    func url() -> URL? { connectedURL }
}

private actor RealtimeMockHardwareBridge: AgentHardwareBridge {
    private(set) var captureCalls: Int = 0
    private(set) var lastCapturePreSpeech: String?
    private(set) var lastCaptureCountdown: Int = -1
    private(set) var studioLightCalls: Int = 0
    private(set) var snapshots: [AgentSessionSnapshot] = []

    private let inspectionJPEG: Data
    private let initialObserveJPEG: Data

    init(
        inspectionJPEG: Data = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0xFF, 0xD9]),
        initialObserveJPEG: Data? = nil
    ) {
        self.inspectionJPEG = inspectionJPEG
        self.initialObserveJPEG = initialObserveJPEG ?? inspectionJPEG
    }

    func currentShootingContext() async -> (actuator: ActuatorMode, role: ShootingRole, policy: EnvironmentPolicy, isRearCamera: Bool) {
        (.stationaryProp(orientationDegrees: 0.0), .soloPropped, .privateStudio, false)
    }

    func currentTelemetryAndCapabilities() async -> (CameraTelemetry, CameraCapabilityProfile) {
        (.neutral, .iPhone16Main)
    }

    func observeScene(highRes: Bool) async throws -> (jpegData: Data, telemetry: CameraTelemetry, actuator: ActuatorMode) {
        (initialObserveJPEG, .neutral, .stationaryProp(orientationDegrees: 0.0))
    }

    func scanEnvironment(whileActingSpeech: String?) async throws -> [AgentScanKeyframe] { [] }

    func moveCamera(yawDeltaDeg: Double, pitchDeltaDeg: Double, whileActingSpeech: String?) async throws -> AgentMoveResult {
        AgentMoveResult(movedByGimbal: false, actualYawDeg: 0, actualPitchDeg: 0, jpegData: inspectionJPEG)
    }

    func configureCamera(
        zoomFactor: Double?, evBias: Double?, wbKelvin: Double?, opticalIntent: OpticalIntent?,
        filmLUTID: String?, aspectRatio: String?, trackingEnabled: Bool?, framingMode: GimbalFramingMode?
    ) async throws -> String { "ok" }

    func controlStudioLight(mode: StudioLightMode, warmth: StudioLightWarmth, intensity: Double) async throws -> String {
        studioLightCalls += 1; return "light:\(mode.rawValue)"
    }

    func speakAndDirect(speech: String, expectReply: Bool, waitForReady: Bool, maxWaitSeconds: Double) async throws -> AgentSpeakResult {
        AgentSpeakResult()
    }

    func captureShot(planShotID: String?, preSpeech: String?, countdownFrom: Int, style: AgentCaptureStyle, saveRAW: Bool) async throws -> AgentCaptureOutcome {
        captureCalls += 1
        lastCapturePreSpeech = preSpeech
        lastCaptureCountdown = countdownFrom
        let shot = CapturedAgentShot(shotID: "shot_rt_\(captureCalls)", planShotID: planShotID, phAssetLocalID: "ph_\(captureCalls)")
        return AgentCaptureOutcome(shot: shot, inspectionJPEG: inspectionJPEG)
    }

    func playImmediatePostShutterComfort() async {}
    func interruptSpeechAndWait() async {}
    func onSnapshotUpdated(_ snapshot: AgentSessionSnapshot) async { snapshots.append(snapshot) }
    func stats() -> (captures: Int, preSpeech: String?, countdown: Int, lights: Int, last: AgentSessionSnapshot?) {
        (captureCalls, lastCapturePreSpeech, lastCaptureCountdown, studioLightCalls, snapshots.last)
    }
}

// MARK: - V5.0 Qwen-Omni Realtime Test Suite

public enum QwenRealtimeTestSuite {
    public static func runAll(_ runner: inout TestRunner) async {

        runner.run("QwenRealtimeTests.urlResolutionAndWorkspaceValidation") {
            let bjConfig = QwenRealtimeConfiguration(workspaceID: "llm-abc123", region: .beijing)
            let bjURL = try bjConfig.resolveWebSocketURL()
            try assertEqual(
                bjURL.absoluteString,
                "wss://llm-abc123.cn-beijing.maas.aliyuncs.com/api-ws/v1/realtime?model=qwen3.8-omni-flash-realtime"
            )

            let sgConfig = QwenRealtimeConfiguration(workspaceID: "llm-sg99", region: .singapore)
            let sgURL = try sgConfig.resolveWebSocketURL()
            try assertEqual(
                sgURL.absoluteString,
                "wss://llm-sg99.ap-southeast-1.maas.aliyuncs.com/api-ws/v1/realtime?model=qwen3.8-omni-flash-realtime"
            )

            // Custom URL must strip secret-bearing query params and append model.
            let customConfig = QwenRealtimeConfiguration(
                region: .custom,
                customWebSocketURLString: "wss://proxy.example.com/api-ws/v1/realtime?api_key=sk-secret99999999"
            )
            let customURL = try customConfig.resolveWebSocketURL()
            try assertFalse(customURL.absoluteString.contains("secret99999999"))
            try assertFalse(customURL.absoluteString.contains("api_key"))
            try assertTrue(customURL.absoluteString.contains("model=qwen3.8-omni-flash-realtime"))

            do {
                _ = try QwenRealtimeConfiguration(workspaceID: "  ", region: .beijing).resolveWebSocketURL()
                try fail("Expected missingWorkspaceID")
            } catch let err as QwenRealtimeError {
                try assertEqual(err, .missingWorkspaceID)
            }

            do {
                _ = try QwenRealtimeConfiguration(workspaceID: "bad/host?x=1", region: .beijing).resolveWebSocketURL()
                try fail("Expected invalidWorkspaceID")
            } catch let err as QwenRealtimeError {
                if case .invalidWorkspaceID = err {} else { try fail("Wrong error: \(err)") }
            }

            do {
                _ = try QwenRealtimeConfiguration(
                    region: .custom,
                    customWebSocketURLString: "ws://insecure.example.com/realtime"
                ).resolveWebSocketURL()
                try fail("Expected insecureWebSocketScheme")
            } catch let err as QwenRealtimeError {
                try assertEqual(err, .insecureWebSocketScheme("ws"))
            }
        }

        runner.run("QwenRealtimeTests.wireCodecSessionUpdateDualAudioEventsAnd256KBCap") {
            let updateJSON = QwenRealtimeClientEvent.sessionUpdate(
                instructions: "test prompt",
                voice: "Tina",
                tools: AgentPromptBuilder.realtimeToolDefinitions
            )
            let parsed = try JSONDecoder().decode(AgentJSONValue.self, from: Data(updateJSON.utf8))
            try assertEqual(parsed["type"]?.stringValue, "session.update")
            try assertNil(parsed["session"]?["input_audio_format"])
            try assertNil(parsed["session"]?["output_audio_format"])
            try assertEqual(parsed["session"]?["audio"]?["input"]?["format"]?["type"]?.stringValue, "pcm")
            try assertEqual(parsed["session"]?["audio"]?["input"]?["format"]?["sample_rate"]?.intValue, 16_000)
            try assertEqual(parsed["session"]?["audio"]?["output"]?["format"]?["type"]?.stringValue, "pcm")
            try assertEqual(parsed["session"]?["audio"]?["output"]?["format"]?["sample_rate"]?.intValue, 24_000)
            try assertEqual(parsed["session"]?["audio"]?["output"]?["voice"]?.stringValue, "Tina")
            try assertEqual(parsed["session"]?["input_audio_transcription"]?["model"]?.stringValue, "qwen3-asr-flash-realtime")
            try assertEqual(parsed["session"]?["turn_detection"]?["type"]?.stringValue, "server_vad")
            try assertNil(parsed["session"]?["turn_detection"]?["eagerness"])
            try assertEqual(parsed["session"]?["turn_detection"]?["threshold"]?.doubleValue ?? -1, 0.45, accuracy: 1e-6)
            try assertEqual(parsed["session"]?["turn_detection"]?["prefix_padding_ms"]?.intValue, 300)
            try assertEqual(parsed["session"]?["turn_detection"]?["silence_duration_ms"]?.intValue, 650)
            try assertEqual(parsed["session"]?["turn_detection"]?["create_response"]?.boolValue, true)
            try assertEqual(parsed["session"]?["turn_detection"]?["interrupt_response"]?.boolValue, true)
            try assertEqual(parsed["session"]?["tools"]?.arrayValue?.count, 8)

            // 256KB Base64 ceiling check
            let smallJPEG = Data(repeating: 0xAA, count: 1024)
            let imgJSON = try QwenRealtimeClientEvent.inputImageAppend(jpegData: smallJPEG)
            try assertTrue(imgJSON.contains("input_image_buffer.append"))

            let oversized = Data(repeating: 0xBB, count: 200_000) // ~266KB base64 > 256_000
            do {
                _ = try QwenRealtimeClientEvent.inputImageAppend(jpegData: oversized)
                try fail("Expected imagePayloadTooLarge")
            } catch let err as QwenRealtimeError {
                if case .imagePayloadTooLarge = err {} else { try fail("Wrong error: \(err)") }
            }

            // Dual audio & transcript event aliases
            let sampleB64 = Data([0x01, 0x02, 0x03, 0x04]).base64EncodedString()
            let legacyAudio = QwenRealtimeServerEvent.decode(
                from: #"{"type":"response.audio.delta","delta":"\#(sampleB64)"}"#
            )
            let gaAudio = QwenRealtimeServerEvent.decode(
                from: #"{"type":"response.output_audio.delta","delta":"\#(sampleB64)"}"#
            )
            if case .audioDelta(_, _, let d1) = legacyAudio,
               case .audioDelta(_, _, let d2) = gaAudio {
                try assertEqual(d1, Data([0x01, 0x02, 0x03, 0x04]))
                try assertEqual(d2, d1)
            } else {
                try fail("Expected both audio.delta variants to decode")
            }

            let t1 = QwenRealtimeServerEvent.decode(from: #"{"type":"response.audio_transcript.delta","delta":"来"}"#)
            let t2 = QwenRealtimeServerEvent.decode(from: #"{"type":"response.output_audio_transcript.delta","delta":"笑"}"#)
            try assertEqual(t1, .transcriptDelta(responseID: nil, itemID: nil, delta: "来"))
            try assertEqual(t2, .transcriptDelta(responseID: nil, itemID: nil, delta: "笑"))

            // Malformed payload never crashes and redacts secrets
            let malformed = QwenRealtimeServerEvent.decode(from: "not-json sk-secret1234567890")
            if case .malformed(let preview) = malformed {
                try assertFalse(preview.contains("secret1234567890"))
            } else {
                try fail("Expected malformed event")
            }
        }

        await runner.runAsync("QwenRealtimeTests.audioBeforeImageRuleAnd256KBCapInSessionController") {
            let config = QwenRealtimeConfiguration(workspaceID: "llm-test01", region: .beijing)

            // Part A: Strict handshake (`session.created` -> `session.update` -> `session.updated` ->
            // audio -> image -> `conversation.item.create` even when `initialGoal == nil` -> `response.create`).
            let seededTransport = MockQwenTransport()
            await seededTransport.enqueueServerEvent(#"{"type":"session.created","session":{"id":"sess_seed"}}"#)
            await seededTransport.enqueueServerEvent(#"{"type":"session.updated","session":{"id":"sess_seed"}}"#)
            let seededBridge = RealtimeMockHardwareBridge()
            let seededController = QwenRealtimeSessionController(bridge: seededBridge, transportFactory: { seededTransport }, visionCritic: NoOpVisionCritic())
            try await seededController.startSession(configuration: config, apiKey: "sk-unit_test_secret_99999", initialGoal: nil)
            let seededSent = await seededTransport.sentEvents()
            let sUpdateIdx = seededSent.firstIndex { $0.contains("session.update") }
            let sAudioIdx = seededSent.firstIndex { $0.contains("input_audio_buffer.append") }
            let sImageIdx = seededSent.firstIndex { $0.contains("input_image_buffer.append") }
            let sUserItemIdx = seededSent.firstIndex { $0.contains("conversation.item.create") && $0.contains("input_text") }
            let sRespIdx = seededSent.firstIndex { $0.contains("response.create") }
            try assertNotNil(sUpdateIdx)
            try assertNotNil(sAudioIdx)
            try assertNotNil(sImageIdx)
            try assertNotNil(sUserItemIdx)
            try assertNotNil(sRespIdx)
            try assertTrue(
                sUpdateIdx! < sAudioIdx!
                    && sAudioIdx! < sImageIdx!
                    && sImageIdx! < sUserItemIdx!
                    && sUserItemIdx! < sRespIdx!
            )
            await seededController.stop()

            // Part A2: If server rejects `session.update` with `error`, `startSession` MUST fail before `response.create`.
            let badUpdateTransport = MockQwenTransport()
            await badUpdateTransport.enqueueServerEvent(#"{"type":"session.created","session":{"id":"sess_bad"}}"#)
            await badUpdateTransport.enqueueServerEvent(#"{"type":"error","error":{"code":"invalid_request","message":"bad audio schema"}}"#)
            let badController = QwenRealtimeSessionController(bridge: seededBridge, transportFactory: { badUpdateTransport }, visionCritic: NoOpVisionCritic())
            do {
                try await badController.startSession(configuration: config, apiKey: "sk-unit_test_secret_99999")
                try fail("Expected startSession to fail on session.update error")
            } catch let err as QwenRealtimeError {
                if case .serverError(let code, _) = err {
                    try assertEqual(code, "invalid_request")
                } else {
                    try fail("Wrong error: \(err)")
                }
            }
            let badSent = await badUpdateTransport.sentEvents()
            try assertFalse(badSent.contains { $0.contains("response.create") })

            // Part B: Without an initial camera frame, video frames MUST stay blocked until first audio chunk arrives.
            let transport = MockQwenTransport()
            await transport.enqueueServerEvent(#"{"type":"session.created","session":{"id":"sess_b"}}"#)
            await transport.enqueueServerEvent(#"{"type":"session.updated","session":{"id":"sess_b"}}"#)
            let bridge = RealtimeMockHardwareBridge(initialObserveJPEG: Data())
            let controller = QwenRealtimeSessionController(bridge: bridge, transportFactory: { transport }, visionCritic: NoOpVisionCritic())
            try await controller.startSession(configuration: config, apiKey: "sk-unit_test_secret_99999")

            let headers = await transport.headers()
            try assertEqual(headers["Authorization"], "Bearer sk-unit_test_secret_99999")

            let smallJPEG = Data([0xFF, 0xD8, 0xFF, 0xD9])
            let beforeAudio = await controller.sendVideoFrameJPEG(smallJPEG)
            try assertFalse(beforeAudio)

            let pcm = Data(repeating: 0x00, count: 3200)
            let sentAudio = await controller.sendAudioPCM16(pcm)
            try assertTrue(sentAudio)
            let hasAudio = await controller.hasSentAudio
            try assertTrue(hasAudio)
            let afterAudio = await controller.sendVideoFrameJPEG(smallJPEG)
            try assertTrue(afterAudio)

            // Oversized un-reencodable raw bytes (> 256KB base64) MUST be dropped safely
            let oversized = Data(repeating: 0x7F, count: 210_000)
            let sentOversized = await controller.sendVideoFrameJPEG(oversized)
            try assertFalse(sentOversized)

            let sent = await transport.sentEvents()
            let audioIdx = sent.firstIndex { $0.contains("input_audio_buffer.append") }
            let imageIdx = sent.firstIndex { $0.contains("input_image_buffer.append") }
            try assertNotNil(audioIdx)
            try assertNotNil(imageIdx)
            try assertTrue(audioIdx! < imageIdx!)
            try assertEqual(sent.filter { $0.contains("input_image_buffer.append") }.count, 1)

            await controller.stop()
        }

        await runner.runAsync("QwenRealtimeTests.dualAudioDeltaBargeInFlushAndSubtitleStreaming") {
            actor MediaSink {
                var audioChunks: [Data] = []
                var flushCount: Int = 0
                func append(_ data: Data) { audioChunks.append(data) }
                func flush() { flushCount += 1 }
                func snapshot() -> ([Data], Int) { (audioChunks, flushCount) }
            }

            let transport = MockQwenTransport()
            await transport.enqueueServerEvent(#"{"type":"session.created","session":{"id":"sess_audio"}}"#)
            await transport.enqueueServerEvent(#"{"type":"session.updated","session":{"id":"sess_audio"}}"#)
            let bridge = RealtimeMockHardwareBridge()
            let sink = MediaSink()

            let controller = QwenRealtimeSessionController(
                bridge: bridge,
                transportFactory: { transport },
                callbacks: QwenRealtimeCallbacks(
                    onAudioDelta: { await sink.append($0); return true },
                    onBargeInFlushAudio: { await sink.flush() }
                ),
                visionCritic: NoOpVisionCritic()
            )
            let config = QwenRealtimeConfiguration(workspaceID: "llm-test02", region: .beijing)
            try await controller.startSession(configuration: config, apiKey: "sk-unit_test_secret_88888")

            let chunk1 = Data([0x10, 0x20]).base64EncodedString()
            let chunk2 = Data([0x30, 0x40]).base64EncodedString()
            await transport.enqueueServerEvent(#"{"type":"response.audio.delta","delta":"\#(chunk1)"}"#)
            await transport.enqueueServerEvent(#"{"type":"response.output_audio.delta","delta":"\#(chunk2)"}"#)
            await transport.enqueueServerEvent(#"{"type":"response.audio_transcript.delta","delta":"构图真好看，来笑一下！"}"#)
            await transport.enqueueServerEvent(#"{"type":"input_audio_buffer.speech_started"}"#)

            try await Task.sleep(nanoseconds: 80_000_000)

            let (chunks, flushes) = await sink.snapshot()
            try assertEqual(chunks.count, 2)
            try assertEqual(chunks[0], Data([0x10, 0x20]))
            try assertEqual(chunks[1], Data([0x30, 0x40]))
            try assertTrue(flushes >= 1)

            let snap = await controller.currentSnapshot
            try assertEqual(snap.phase, .listening)
            try assertFalse(snap.latestSubtitle.contains("构图"))

            await controller.stop()
        }

        await runner.runAsync("QwenRealtimeTests.toolCallExecutionDedupeCapturePhotoPushAndFinish") {
            let transport = MockQwenTransport()
            await transport.enqueueServerEvent(#"{"type":"session.created","session":{"id":"sess_tool"}}"#)
            await transport.enqueueServerEvent(#"{"type":"session.updated","session":{"id":"sess_tool"}}"#)
            let bridge = RealtimeMockHardwareBridge()
            let controller = QwenRealtimeSessionController(
                bridge: bridge,
                transportFactory: { transport },
                visionCritic: NoOpVisionCritic()
            )
            let config = QwenRealtimeConfiguration(workspaceID: "llm-test03", region: .beijing)
            try await controller.startSession(configuration: config, apiKey: "sk-unit_test_secret_77777")

            // Emit BOTH function_call_arguments.done AND output_item.done for the SAME call_id -> MUST execute ONCE!
            await transport.enqueueServerEvent(
                #"{"type":"response.output_item.added","item":{"type":"function_call","call_id":"call_cap_1","name":"capture_shot"}}"#
            )
            await transport.enqueueServerEvent(
                #"{"type":"response.function_call_arguments.done","call_id":"call_cap_1","arguments":"{\"countdown_from\":0,\"style\":\"candidMotion\"}"}"#
            )
            await transport.enqueueServerEvent(
                #"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"call_cap_1","name":"capture_shot","arguments":"{\"countdown_from\":0,\"style\":\"candidMotion\"}"}}"#
            )
            await transport.enqueueServerEvent(
                #"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"call_fin_1","name":"finish_shoot","arguments":"{\"summary_speech\":\"收工！这张绝了！\",\"top_shot_ids\":[\"shot_rt_1\"]}"}}"#
            )

            try await Task.sleep(nanoseconds: 120_000_000)

            let bridgeStats = await bridge.stats()
            try assertEqual(bridgeStats.captures, 1)
            try assertNil(bridgeStats.preSpeech)
            try assertEqual(bridgeStats.countdown, 0)

            let sent = await transport.sentEvents()
            let toolOutputs = sent.filter { $0.contains("function_call_output") && $0.contains("call_cap_1") }
            try assertEqual(toolOutputs.count, 1)
            // After capture_shot, controller must push freshly captured inspection photo via input_image_buffer.append
            let audioIdx = sent.firstIndex { $0.contains("input_audio_buffer.append") }
            let imageIdx = sent.firstIndex { $0.contains("input_image_buffer.append") }
            try assertNotNil(audioIdx)
            try assertNotNil(imageIdx)
            try assertTrue(audioIdx! < imageIdx!)

            let snap = await controller.currentSnapshot
            try assertEqual(snap.phase, .finished)
            try assertEqual(snap.topShotIDs, ["shot_rt_1"])
            // P0 Billing Guard: finish_shoot MUST immediately close the Bailian WebSocket transport!
            let connectedAfterFinish = await controller.isConnected
            let closeCalls = await transport.closeCount
            try assertFalse(connectedAfterFinish)
            try assertTrue(closeCalls >= 1)

            await controller.stop()
        }

        await runner.runAsync("QwenRealtimeTests.testConnectionHandshakeErrorsAndZeroSecretLeak") {
            FuguangLog.clearBuffer()
            defer { FuguangLog.clearBuffer() }

            let secret = "sk-qwen_connection_secret_123456"
            let config = QwenRealtimeConfiguration(workspaceID: "llm-probe1", region: .beijing)

            // 1. Missing API key
            do {
                _ = try await QwenRealtimeSessionController.testConnection(configuration: config, apiKey: "   ")
                try fail("Expected missingAPIKey")
            } catch let err as QwenRealtimeError {
                try assertEqual(err, .missingAPIKey)
            }

            // 2. Successful full handshake: session.created -> full session.update -> session.updated
            let okTransport = MockQwenTransport()
            await okTransport.enqueueServerEvent(#"{"type":"session.created","session":{"id":"sess_1"}}"#)
            await okTransport.enqueueServerEvent(#"{"type":"session.updated","session":{"id":"sess_1"}}"#)
            let okMessage = try await QwenRealtimeSessionController.testConnection(
                configuration: config,
                apiKey: secret,
                timeoutSeconds: 3.0,
                transportFactory: { okTransport }
            )
            try assertTrue(okMessage.contains("qwen3.8-omni-flash-realtime"))
            let okHeaders = await okTransport.headers()
            try assertEqual(okHeaders["Authorization"], "Bearer \(secret)")
            let okSent = await okTransport.sentEvents()
            try assertEqual(okSent.count, 1)
            try assertTrue(okSent[0].contains("session.update") && okSent[0].contains("capture_shot") && okSent[0].contains("\"audio\""))

            // 3. Server error AFTER session.created MUST fail (never return early on session.created!) + redact secret
            let errTransport = MockQwenTransport()
            await errTransport.enqueueServerEvent(#"{"type":"session.created","session":{"id":"sess_2"}}"#)
            await errTransport.enqueueServerEvent(
                #"{"type":"error","error":{"code":"InvalidApiKey","message":"Rejected Bearer \#(secret)"}}"#
            )
            do {
                _ = try await QwenRealtimeSessionController.testConnection(
                    configuration: config,
                    apiKey: secret,
                    timeoutSeconds: 3.0,
                    transportFactory: { errTransport }
                )
                try fail("Expected serverError")
            } catch let err as QwenRealtimeError {
                if case .serverError(let code, let message) = err {
                    try assertEqual(code, "InvalidApiKey")
                    try assertFalse(message.contains(secret))
                } else {
                    try fail("Wrong error: \(err)")
                }
            }

            // 4. Silent hanging socket MUST unblock and throw `.connectionTimeout` promptly via `transport.close`.
            let hangTransport = MockQwenTransport()
            do {
                _ = try await QwenRealtimeSessionController.testConnection(
                    configuration: config,
                    apiKey: secret,
                    timeoutSeconds: 1.0,
                    transportFactory: { hangTransport }
                )
                try fail("Expected connectionTimeout")
            } catch let err as QwenRealtimeError {
                try assertEqual(err, .connectionTimeout)
            }
            let hangCloses = await hangTransport.closeCount
            try assertTrue(hangCloses >= 1)

            for entry in FuguangLog.recentEntries() {
                try assertFalse(entry.contains(secret))
            }
        }

        runner.run("QwenRealtimeTests.v50PromptsEnforceFourHardStopsAndEightRealtimeTools") {
            let expectedTools: [AgentToolName] = [
                .configureCamera, .moveCamera, .scanEnvironment, .controlStudioLight,
                .captureShot, .updateShootPlan, .markShotVerdict, .finishShoot
            ]
            try assertEqual(AgentPromptBuilder.realtimeToolDefinitions.count, 8)
            try assertEqual(AgentPromptBuilder.realtimeToolDefinitions.map(\.name), expectedTools.map(\.rawValue))
            try assertFalse(AgentPromptBuilder.realtimeToolDefinitions.contains { $0.name == "speak_and_direct" })
            try assertFalse(AgentPromptBuilder.realtimeToolDefinitions.contains { $0.name == "observe_scene" })

            for prompt in [AgentPromptBuilder.systemPrompt, AgentPromptBuilder.realtimeSystemPrompt] {
                try assertTrue(prompt.contains("35%"))
                try assertTrue(prompt.contains("screenRing"))
                try assertTrue(prompt.contains("45°"))
                try assertTrue(prompt.contains("眼镜"))
                try assertTrue(prompt.contains("往前探"))
                try assertTrue(prompt.contains("最多只说 1 次"))
                try assertFalse(prompt.contains("这束窗光打在侧脸上绝了"))
            }
            try assertTrue(AgentPromptBuilder.realtimeSystemPrompt.contains("countdown_from: 0"))
        }
    }
}
