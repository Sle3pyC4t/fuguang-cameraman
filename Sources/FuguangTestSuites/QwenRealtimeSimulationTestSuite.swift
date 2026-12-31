import Foundation
import FuguangCore

// MARK: - Behavioral Timeline Simulation Mock Transport & Bridge

private actor SimQwenTransport: QwenRealtimeTransport {
    private var incoming: [String] = []
    private var waiters: [CheckedContinuation<String, Error>] = []
    private var isClosed = false
    private(set) var sent: [String] = []
    private var failNextSend: Bool = false

    func connect(url: URL, headers: [String: String]) async throws { isClosed = false; failNextSend = false }
    func setFailNextSend(_ fail: Bool) { failNextSend = fail }
    func send(text: String) async throws {
        if isClosed || failNextSend { throw QwenRealtimeError.transportClosed(reason: "closed") }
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
        push(#"{"type":"session.created","session":{"id":"sim_1"}}"#)
        push(#"{"type":"session.updated","session":{"id":"sim_1"}}"#)
    }

    func allSent() -> [String] { sent }
    func resetSent() { sent.removeAll() }
}

private actor SimHardwareBridge: AgentHardwareBridge {
    private(set) var observeCalls = 0
    private(set) var configureCalls = 0
    private(set) var captureCalls = 0
    private var captureDelayNanos: UInt64 = 0
    private let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0xFF, 0xD9])

    func setCaptureDelayNanos(_ nanos: UInt64) { captureDelayNanos = nanos }

    func currentShootingContext() async -> (actuator: ActuatorMode, role: ShootingRole, policy: EnvironmentPolicy, isRearCamera: Bool) {
        (.stationaryProp(orientationDegrees: 0), .soloPropped, .privateStudio, false)
    }
    func currentTelemetryAndCapabilities() async -> (CameraTelemetry, CameraCapabilityProfile) { (.neutral, .iPhone16Main) }

    func observeScene(highRes: Bool) async throws -> (jpegData: Data, telemetry: CameraTelemetry, actuator: ActuatorMode) {
        observeCalls += 1
        return (sampleJPEG, .neutral, .stationaryProp(orientationDegrees: 0))
    }
    func scanEnvironment(whileActingSpeech: String?) async throws -> [AgentScanKeyframe] { [] }
    func moveCamera(yawDeltaDeg: Double, pitchDeltaDeg: Double, whileActingSpeech: String?) async throws -> AgentMoveResult {
        AgentMoveResult(movedByGimbal: false, actualYawDeg: 0, actualPitchDeg: 0, jpegData: sampleJPEG)
    }
    func configureCamera(
        zoomFactor: Double?, evBias: Double?, wbKelvin: Double?, opticalIntent: OpticalIntent?,
        filmLUTID: String?, aspectRatio: String?, trackingEnabled: Bool?, framingMode: GimbalFramingMode?
    ) async throws -> String {
        configureCalls += 1; return "ok"
    }
    func controlStudioLight(mode: StudioLightMode, warmth: StudioLightWarmth, intensity: Double) async throws -> String { "ok" }
    func speakAndDirect(speech: String, expectReply: Bool, waitForReady: Bool, maxWaitSeconds: Double) async throws -> AgentSpeakResult {
        AgentSpeakResult()
    }
    func captureShot(planShotID: String?, preSpeech: String?, countdownFrom: Int, style: AgentCaptureStyle, saveRAW: Bool) async throws -> AgentCaptureOutcome {
        if captureDelayNanos > 0 { try await Task.sleep(nanoseconds: captureDelayNanos) }
        captureCalls += 1
        let shot = CapturedAgentShot(shotID: "sim_shot_\(captureCalls)", planShotID: planShotID, phAssetLocalID: "ph_\(captureCalls)")
        return AgentCaptureOutcome(shot: shot, inspectionJPEG: sampleJPEG)
    }
    func playImmediatePostShutterComfort() async {}
    func interruptSpeechAndWait() async {}
    func onSnapshotUpdated(_ snapshot: AgentSessionSnapshot) async {}
    func counts() -> (observe: Int, configure: Int, capture: Int) { (observeCalls, configureCalls, captureCalls) }
}

// MARK: - V5.1 Behavioral Timeline Simulation Suite

public enum QwenRealtimeSimulationTestSuite {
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
        let config = QwenRealtimeConfiguration(workspaceID: "llm-sim01", region: .beijing)
        let apiKey = "sk-sim_unit_test_key_123456"

        // Timeline 1: Silent-obedience visual check-in (waits for playback drained, triggers check-in, caps at 2!)
        await runner.runAsync("QwenSimTests.silentObedienceCheckInAndMaxTwoCap") {
            let transport = SimQwenTransport()
            await transport.enqueueHandshake()
            let bridge = SimHardwareBridge()
            let controller = QwenRealtimeSessionController(
                bridge: bridge,
                transportFactory: { transport },
                callbacks: QwenRealtimeCallbacks(onAudioDelta: { _ in true }),
                silentCheckInDelaySeconds: 0.08,
                thinkingWatchdogSeconds: 2.0,
                visionCritic: NoOpVisionCritic()
            )
            try await controller.startSession(configuration: config, apiKey: apiKey)
            await transport.resetSent()

            let pcmB64 = Data(repeating: 0x11, count: 4800).base64EncodedString()
            // Directive 1 -> speaker plays -> must stay `.speaking` until `notifyPlaybackDrained()`!
            await transport.push(#"{"type":"response.created","response":{"id":"r1"}}"#)
            await transport.push(#"{"type":"response.audio.delta","response_id":"r1","delta":"\#(pcmB64)"}"#)
            await transport.push(#"{"type":"response.audio_transcript.done","response_id":"r1","transcript":"身子微侧一点"}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r1","status":"completed"}}"#)
            await waitUntil { await controller.currentSnapshot.phase == .speaking }

            let phaseWhilePlaying = await controller.currentSnapshot.phase
            try assertEqual(phaseWhilePlaying, .speaking)

            // Speaker drains -> transitions to `.listening` -> 80ms silent obedience triggers Check-In #1!
            await controller.notifyPlaybackDrained()
            let phaseAfterDrain = await controller.currentSnapshot.phase
            try assertEqual(phaseAfterDrain, .listening)

            await waitUntil {
                let sent = await transport.allSent()
                return sent.filter { $0.contains("[现场自动检查]") }.count >= 1
                    && sent.contains { $0.contains("response.create") }
            }
            let sent1 = await transport.allSent()
            try assertEqual(sent1.filter { $0.contains("[现场自动检查]") }.count, 1)
            try assertTrue(sent1.contains { $0.contains("input_image_buffer.append") })
            try assertTrue(sent1.contains { $0.contains("response.create") })

            // Directive 2 -> Check-In #2 fires cleanly
            await transport.push(#"{"type":"response.created","response":{"id":"r2"}}"#)
            await transport.push(#"{"type":"response.audio_transcript.done","response_id":"r2","transcript":"很好，准备！"}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r2","status":"completed"}}"#)
            await waitUntil {
                let sent = await transport.allSent()
                return sent.filter { $0.contains("[现场自动检查]") }.count >= 2
            }
            let sent2 = await transport.allSent()
            try assertEqual(sent2.filter { $0.contains("[现场自动检查]") }.count, 2)

            // Directive 3 -> MUST NOT fire Check-In #3 (max-2 circuit breaker!)
            await transport.push(#"{"type":"response.created","response":{"id":"r3"}}"#)
            await transport.push(#"{"type":"response.audio_transcript.done","response_id":"r3","transcript":"随时告诉我再拍"}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r3","status":"completed"}}"#)
            try await Task.sleep(nanoseconds: 220_000_000)
            let sent3 = await transport.allSent()
            try assertEqual(sent3.filter { $0.contains("[现场自动检查]") }.count, 2)

            await controller.stop()
        }

        // Timeline 2: Zero-blocking parallel multi-tool batching on `response.done` (single `response.create`!)
        await runner.runAsync("QwenSimTests.parallelMultiToolBatchingOnResponseDone") {
            let transport = SimQwenTransport()
            await transport.enqueueHandshake()
            let bridge = SimHardwareBridge()
            let controller = QwenRealtimeSessionController(bridge: bridge, transportFactory: { transport }, visionCritic: NoOpVisionCritic())
            try await controller.startSession(configuration: config, apiKey: apiKey)
            await transport.resetSent()
            let baselineConfigures = await bridge.counts().configure

            await transport.push(#"{"type":"response.created","response":{"id":"r_batch"}}"#)
            await transport.push(#"{"type":"response.output_item.added","item":{"type":"function_call","call_id":"c1","name":"configure_camera"}}"#)
            await transport.push(#"{"type":"response.function_call_arguments.done","call_id":"c1","arguments":"{\"zoom_factor\":2.0}"}"#)
            await transport.push(#"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"c1","name":"configure_camera","arguments":"{\"zoom_factor\":2.0}"}}"#)
            await transport.push(#"{"type":"response.output_item.added","item":{"type":"function_call","call_id":"c2","name":"capture_shot"}}"#)
            await transport.push(#"{"type":"response.function_call_arguments.done","call_id":"c2","arguments":"{\"countdown_from\":0,\"style\":\"candidMotion\"}"}"#)
            try await Task.sleep(nanoseconds: 40_000_000)

            // Before `response.done`, batch stays queued (0 premature executions beyond baseline!)
            let preCounts = await bridge.counts()
            try assertEqual(preCounts.configure, baselineConfigures)
            try assertEqual(preCounts.capture, 0)

            await transport.push(#"{"type":"response.done","response":{"id":"r_batch","status":"completed"}}"#)
            await waitUntil {
                let sent = await transport.allSent()
                return await bridge.counts().capture == 1 && sent.contains { $0.contains("response.create") }
            }

            let postCounts = await bridge.counts()
            try assertEqual(postCounts.configure, baselineConfigures + 1)
            try assertEqual(postCounts.capture, 1)

            let sent = await transport.allSent()
            try assertEqual(sent.filter { $0.contains("function_call_output") }.count, 2)
            try assertEqual(sent.filter { $0.contains("input_image_buffer.append") }.count, 1)
            try assertEqual(sent.filter { $0.contains("response.create") }.count, 1)

            await controller.stop()
        }

        // Timeline 3: Barge-in drops stale audio/subtitles from cancelled response & `response.cancel` only when active
        await runner.runAsync("QwenSimTests.bargeInDropsStaleAudioAndOnlyCancelsActiveResponse") {
            actor AudioRecorder {
                var chunks: [Data] = []
                var flushes = 0
                func add(_ d: Data) { chunks.append(d) }
                func flush() { flushes += 1 }
                func state() -> ([Data], Int) { (chunks, flushes) }
            }

            let transport = SimQwenTransport()
            await transport.enqueueHandshake()
            let bridge = SimHardwareBridge()
            let rec = AudioRecorder()
            let controller = QwenRealtimeSessionController(
                bridge: bridge,
                transportFactory: { transport },
                callbacks: QwenRealtimeCallbacks(
                    onAudioDelta: { await rec.add($0); return true },
                    onBargeInFlushAudio: { await rec.flush() }
                ),
                visionCritic: NoOpVisionCritic()
            )
            try await controller.startSession(configuration: config, apiKey: apiKey)
            await transport.resetSent()

            // Calling cancelActiveResponse when NO active response exists must NOT send `response.cancel`
            await controller.cancelActiveResponse()
            let cancelWhenIdle = await transport.allSent().filter { $0.contains("response.cancel") }
            try assertEqual(cancelWhenIdle.count, 0)

            let old1 = Data([0xAA, 0x01]).base64EncodedString()
            let oldStale = Data([0xAA, 0x99]).base64EncodedString()
            let newFresh = Data([0xBB, 0x02]).base64EncodedString()

            await transport.push(#"{"type":"response.created","response":{"id":"r_old"}}"#)
            await transport.push(#"{"type":"response.audio.delta","response_id":"r_old","delta":"\#(old1)"}"#)
            await transport.push(#"{"type":"input_audio_buffer.speech_started"}"#)
            // Trailing in-flight chunks for cancelled `r_old` MUST be dropped!
            await transport.push(#"{"type":"response.audio.delta","response_id":"r_old","delta":"\#(oldStale)"}"#)
            await transport.push(#"{"type":"response.audio_transcript.delta","response_id":"r_old","delta":"旧字幕不该出现"}"#)
            // Fresh `r_new` MUST pass through!
            await transport.push(#"{"type":"response.created","response":{"id":"r_new"}}"#)
            await transport.push(#"{"type":"response.audio.delta","response_id":"r_new","delta":"\#(newFresh)"}"#)
            await transport.push(#"{"type":"response.audio_transcript.done","response_id":"r_new","transcript":"好的，现在拍！"}"#)
            await waitUntil { await controller.currentSnapshot.latestSubtitle == "好的，现在拍！" }

            let (chunks, flushes) = await rec.state()
            try assertEqual(chunks, [Data([0xAA, 0x01]), Data([0xBB, 0x02])])
            try assertTrue(flushes >= 1)
            let subtitle = await controller.currentSnapshot.latestSubtitle
            try assertEqual(subtitle, "好的，现在拍！")

            // Active response IS running (`r_new`) -> `cancelActiveResponse()` MUST send `response.cancel`
            await controller.cancelActiveResponse()
            let cancelWhenActive = await transport.allSent().filter { $0.contains("response.cancel") }
            try assertEqual(cancelWhenActive.count, 1)

            await controller.stop()
        }

        // Timeline 4: `sendQuickText` attaches fresh live frame + `preserveSessionState: true` preserves captured shots
        await runner.runAsync("QwenSimTests.sendQuickTextAttachesFreshFrameAndPreservesShotsOnReconnect") {
            let t1 = SimQwenTransport()
            await t1.enqueueHandshake()
            let t2 = SimQwenTransport()
            await t2.enqueueHandshake()
            let transports = [t1, t2]
            let idxBox = AILockedBox<Int>(0)
            let bridge = SimHardwareBridge()
            let controller = QwenRealtimeSessionController(
                bridge: bridge,
                transportFactory: {
                    let i = idxBox.get()
                    idxBox.set(min(i + 1, transports.count - 1))
                    return transports[i]
                },
                visionCritic: NoOpVisionCritic()
            )
            try await controller.startSession(configuration: config, apiKey: apiKey)

            // Capture 1 shot in session 1
            await t1.push(#"{"type":"response.created","response":{"id":"r_cap"}}"#)
            await t1.push(#"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"cap1","name":"capture_shot","arguments":"{\"countdown_from\":0}"}}"#)
            await t1.push(#"{"type":"response.done","response":{"id":"r_cap","status":"completed"}}"#)
            await waitUntil { await controller.currentSnapshot.capturedShots.count == 1 }
            let shotsBefore = await controller.currentSnapshot.capturedShots.count
            try assertEqual(shotsBefore, 1)

            // `sendQuickText` MUST send fresh `input_image_buffer.append` BEFORE `conversation.item.create` + `response.create`!
            await t1.resetSent()
            await controller.sendQuickText("我摆好了，直接拍吧！")
            let quickSent = await t1.allSent()
            let imgIdx = quickSent.firstIndex { $0.contains("input_image_buffer.append") }
            let txtIdx = quickSent.firstIndex { $0.contains("conversation.item.create") && $0.contains("我摆好了") }
            let respIdx = quickSent.firstIndex { $0.contains("response.create") }
            try assertNotNil(imgIdx)
            try assertNotNil(txtIdx)
            try assertNotNil(respIdx)
            try assertTrue(imgIdx! < txtIdx! && txtIdx! < respIdx!)

            // Reconnect with `preserveSessionState: true` MUST keep capturedShots & inject `[会话续接]`!
            try await controller.startSession(configuration: config, apiKey: apiKey, initialGoal: nil, preserveSessionState: true)
            let shotsAfter = await controller.currentSnapshot.capturedShots.count
            try assertEqual(shotsAfter, 1)
            let t2Sent = await t2.allSent()
            try assertTrue(t2Sent.contains { $0.contains("[会话续接]") && $0.contains("已拍 1 张") })

            await controller.stop()
        }

        // Timeline 5: `response.done(failed)`, non-fatal server warnings, and `.thinking` watchdog keep session alive
        await runner.runAsync("QwenSimTests.failedResponseNonFatalErrorsAndThinkingWatchdogSurvive") {
            let transport = SimQwenTransport()
            await transport.enqueueHandshake()
            let bridge = SimHardwareBridge()
            let controller = QwenRealtimeSessionController(
                bridge: bridge,
                transportFactory: { transport },
                silentCheckInDelaySeconds: 5.0,
                thinkingWatchdogSeconds: 0.12,
                visionCritic: NoOpVisionCritic()
            )
            try await controller.startSession(configuration: config, apiKey: apiKey)

            // Watchdog recovers stuck Turn-1 `.thinking` -> `.listening` without disconnecting!
            await waitUntil { await controller.currentSnapshot.phase == .listening }
            let afterWatchdogPhase = await controller.currentSnapshot.phase
            let stillConnected1 = await controller.isConnected
            try assertEqual(afterWatchdogPhase, .listening)
            try assertTrue(stillConnected1)

            // Non-fatal server error MUST NOT kill live session
            await transport.push(#"{"type":"error","error":{"code":"response_cancel_not_active","message":"no active response"}}"#)
            await transport.push(#"{"type":"error","error":{"code":"conversation_already_has_active_response","message":"busy"}}"#)
            // Failed `response.done` MUST recover cleanly to `.listening` and redact secrets
            await transport.push(#"{"type":"response.created","response":{"id":"r_fail"}}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r_fail","status":"failed","status_details":{"error":{"message":"rate limit sk-secret99999999"}}}}"#)
            // Fallback `messageItemDone` updates subtitle cleanly
            await transport.push(#"{"type":"response.output_item.done","item":{"type":"message","content":[{"type":"output_text","text":"准备好了，再试一次！"}]}}"#)
            await waitUntil { await controller.currentSnapshot.latestSubtitle == "准备好了，再试一次！" }

            let snap = await controller.currentSnapshot
            let stillConnected2 = await controller.isConnected
            try assertTrue(stillConnected2)
            try assertEqual(snap.phase, .listening)
            try assertEqual(snap.latestSubtitle, "准备好了，再试一次！")

            await controller.stop()
        }

        // Timeline 6: Master Photographer Prompt Red-Team 7-Point Rubric (#384 Section IV)
        runner.run("QwenSimTests.masterPhotographerPromptRedTeamSevenRubricChecks") {
            let prompts = [AgentPromptBuilder.realtimeSystemPrompt, AgentPromptBuilder.systemPrompt]
            for prompt in prompts {
                // 1. Chin forward-and-down jawline rule + ban nagging "把下巴抬起来" + max-1-repeat breaker
                try assertTrue(prompt.contains("往前"))
                try assertTrue(prompt.contains("把下巴抬起来"))
                try assertTrue(prompt.contains("最多只说 1 次"))
                // 2. Dark warm light + forbid dark teal/green LUT on dark faces
                try assertTrue(prompt.contains("screenRing"))
                try assertTrue(prompt.contains("cinestill_800t"))
                // 3. Tool action contract & fast first shot
                try assertTrue(prompt.contains("capture_shot"))
                try assertTrue(prompt.contains("configure_camera"))
                // 4. Human posing secrets (30-45° body angle, hand anchor, breath/micro-motion)
                try assertTrue(prompt.contains("30°–45°"))
                try assertTrue(prompt.contains("杯沿"))
                try assertTrue(prompt.contains("微动态"))
                // 5. Visible Shot-2 upgrade
                try assertTrue(prompt.contains("Visible Upgrade"))
                try assertTrue(prompt.contains("2.0x"))
                // 6. Honest critique
                try assertTrue(prompt.contains("mark_shot_verdict"))
                // 7. Physical & etiquette boundaries
                try assertTrue(prompt.contains("publicSpace"))
                try assertTrue(prompt.contains("soloPropped"))
            }
            // V5.2 Zero-Verbosity Instant Candid Rubric on Realtime prompt:
            try assertTrue(AgentPromptBuilder.realtimeSystemPrompt.contains("6–16 字"))
            try assertTrue(AgentPromptBuilder.realtimeSystemPrompt.contains("我要开始抓拍了"))
            try assertTrue(AgentPromptBuilder.realtimeSystemPrompt.contains("旗舰视觉诊断"))
            try assertEqual(AgentPromptBuilder.realtimeToolDefinitions.count, 8)
            try assertEqual(AgentPromptBuilder.allToolDefinitions.count, 10)
        }

        // Timeline 7 (V5.2 Instant Candid vs Finish Playback Drain):
        // `capture_shot(style: candidMotion)` fires IMMEDIATELY (0ms, no 3s stall!), while `finish_shoot` waits for drain!
        await runner.runAsync("QwenSimTests.countdownCaptureAndFinishWaitForPlaybackDrain") {
            let transport = SimQwenTransport()
            await transport.enqueueHandshake()
            let bridge = SimHardwareBridge()
            let controller = QwenRealtimeSessionController(
                bridge: bridge,
                transportFactory: { transport },
                callbacks: QwenRealtimeCallbacks(onAudioDelta: { _ in true }),
                visionCritic: NoOpVisionCritic()
            )
            try await controller.startSession(configuration: config, apiKey: apiKey)

            let longCountdownPCM = Data(repeating: 0x22, count: 96_000).base64EncodedString() // ~2.0s audio
            // 1. Instant candid capture MUST fire immediately WITHOUT waiting for 2s playback drain!
            await transport.push(#"{"type":"response.created","response":{"id":"r_candid"}}"#)
            await transport.push(#"{"type":"response.audio.delta","response_id":"r_candid","delta":"\#(longCountdownPCM)"}"#)
            await transport.push(#"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"cap_candid","name":"capture_shot","arguments":"{\"countdown_from\":0,\"style\":\"candidMotion\"}"}}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r_candid","status":"completed"}}"#)
            await waitUntil {
                let capCount = await bridge.counts().capture
                let sub = await controller.currentSnapshot.latestSubtitle
                return capCount == 1 && sub == "咔嚓！正在放大审片…"
            }

            let instantCaptures = await bridge.counts().capture
            let postSub = await controller.currentSnapshot.latestSubtitle
            try assertEqual(instantCaptures, 1)
            try assertEqual(postSub, "咔嚓！正在放大审片…")

            // 2. `finish_shoot` MUST still wait for wrap-up speech playback drain before closing WebSocket!
            await transport.push(#"{"type":"response.created","response":{"id":"r_wrap"}}"#)
            await transport.push(#"{"type":"response.audio.delta","response_id":"r_wrap","delta":"\#(longCountdownPCM)"}"#)
            await transport.push(#"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"fin_cd","name":"finish_shoot","arguments":"{\"summary_speech\":\"收工！\",\"top_shot_ids\":[\"sim_shot_1\"]}"}}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r_wrap","status":"completed"}}"#)
            try await Task.sleep(nanoseconds: 60_000_000)

            let connectedWhileWrapSpeaks = await controller.isConnected
            try assertTrue(connectedWhileWrapSpeaks)

            await controller.notifyPlaybackDrained()
            await waitUntil {
                let connected = await controller.isConnected
                let phase = await controller.currentSnapshot.phase
                return !connected && phase == .finished
            }
            let connectedAfterWrap = await controller.isConnected
            let finalPhase = await controller.currentSnapshot.phase
            try assertFalse(connectedAfterWrap)
            try assertEqual(finalPhase, .finished)
        }

        // Timeline 8 (#397 P0-RT-2): `pause()` mid-tool cancels batch cleanly & never resurrects `.thinking`
        await runner.runAsync("QwenSimTests.pauseMidToolCancelsBatchWithoutResurrectingThinking") {
            let transport = SimQwenTransport()
            await transport.enqueueHandshake()
            let bridge = SimHardwareBridge()
            await bridge.setCaptureDelayNanos(250_000_000)
            let controller = QwenRealtimeSessionController(bridge: bridge, transportFactory: { transport }, visionCritic: NoOpVisionCritic())
            try await controller.startSession(configuration: config, apiKey: apiKey)
            await transport.resetSent()

            await transport.push(#"{"type":"response.created","response":{"id":"r_slow"}}"#)
            await transport.push(#"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"cap_slow","name":"capture_shot","arguments":"{\"countdown_from\":0}"}}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r_slow","status":"completed"}}"#)
            try await Task.sleep(nanoseconds: 40_000_000)

            await controller.pause()
            try await Task.sleep(nanoseconds: 80_000_000)

            let phaseAfterPause = await controller.currentSnapshot.phase
            try assertEqual(phaseAfterPause, .paused)
            let postPauseResp = await transport.allSent().filter { $0.contains("response.create") }
            try assertEqual(postPauseResp.count, 0)
            await controller.stop()
        }

        // Timeline 9 (#397 P1-RT-3, P1-RT-5, P1-RT-6): `.publicSpace` suppressed audio transitions instantly,
        // stale cancelled `messageItemDone` is dropped, and `resume()` returns `false` on dead socket!
        await runner.runAsync("QwenSimTests.publicSpaceSuppressedAudioStaleMessageAndDeadSocketResume") {
            let transport = SimQwenTransport()
            await transport.enqueueHandshake()
            let bridge = SimHardwareBridge()
            let controller = QwenRealtimeSessionController(
                bridge: bridge,
                transportFactory: { transport },
                callbacks: QwenRealtimeCallbacks(onAudioDelta: { _ in false }), // `.publicSpace` speaker suppressed!
                visionCritic: NoOpVisionCritic()
            )
            try await controller.startSession(configuration: config, apiKey: apiKey)

            let pcmB64 = Data(repeating: 0x33, count: 96_000).base64EncodedString()
            await transport.push(#"{"type":"response.created","response":{"id":"r_pub"}}"#)
            await transport.push(#"{"type":"response.audio.delta","response_id":"r_pub","delta":"\#(pcmB64)"}"#)
            await transport.push(#"{"type":"response.audio_transcript.done","response_id":"r_pub","transcript":"侧身看窗外"}"#)
            await transport.push(#"{"type":"response.done","response":{"id":"r_pub","status":"completed"}}"#)
            await waitUntil { await controller.currentSnapshot.phase == .listening }

            // Suppressed playback MUST transition IMMEDIATELY to `.listening` (NOT stuck in `.speaking`!)
            let pubPhase = await controller.currentSnapshot.phase
            try assertEqual(pubPhase, .listening)

            // Barge-in cancels `r_cancel`, then stale `messageItemDone(response_id: r_cancel)` MUST be ignored!
            await transport.push(#"{"type":"response.created","response":{"id":"r_cancel"}}"#)
            await transport.push(#"{"type":"input_audio_buffer.speech_started"}"#)
            await transport.push(#"{"type":"response.output_item.done","response_id":"r_cancel","item":{"type":"message","content":[{"type":"output_text","text":"不该出现的旧字幕"}]}}"#)
            try await Task.sleep(nanoseconds: 50_000_000)
            let subAfterStale = await controller.currentSnapshot.latestSubtitle
            try assertEqual(subAfterStale, "侧身看窗外")

            // Pause -> socket dies -> `resume()` MUST return `false` and tear down cleanly!
            await controller.pause()
            await transport.setFailNextSend(true)
            let resumed = await controller.resume()
            try assertFalse(resumed)
            let connectedAfterDeadResume = await controller.isConnected
            try assertFalse(connectedAfterDeadResume)
        }
    }
}
