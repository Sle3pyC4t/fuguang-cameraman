import Foundation
import FuguangCore

/// Native CLI verification suite for Fuguang (扶光) V4.0's `FuguangAgentRuntime`, `AgentPromptBuilder`,
/// `AgentWireTypes`, and `DeepSeekClient.runAgentToolStep` (mirrors `AgentRuntimeTests.swift`).
public enum AgentRuntimeTestSuite {
    private actor OneShotFlag {
        private var tripped = false
        func tryTrip() -> Bool {
            guard !tripped else { return false }
            tripped = true
            return true
        }
    }

    private actor TaskBox {
        private var task: Task<Void, Never>?
        func set(_ t: Task<Void, Never>) { task = t }
        func wait() async { await task?.value }
    }

    private final class BodyRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Data] = []
        func append(_ data: Data) { lock.lock(); items.append(data); lock.unlock() }
        func all() -> [Data] { lock.lock(); defer { lock.unlock() }; return items }
    }

    private final class AgentSuiteURLProtocol: URLProtocol, @unchecked Sendable {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var handlers: [String: (URLRequest, Data) throws -> (HTTPURLResponse, Data)] = [:]

        static func register(host: String, handler: @escaping (URLRequest, Data) throws -> (HTTPURLResponse, Data)) {
            lock.lock(); defer { lock.unlock() }
            handlers[host] = handler
        }

        static func unregister(host: String) {
            lock.lock(); defer { lock.unlock() }
            handlers.removeValue(forKey: host)
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url, let host = url.host else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            Self.lock.lock()
            let handler = Self.handlers[host]
            Self.lock.unlock()
            guard let handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            var body = request.httpBody ?? Data()
            if body.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n > 0 { body.append(buf, count: n) } else { break }
                }
            }
            do {
                let (resp, data) = try handler(request, body)
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    private actor ScriptedClient: DeepSeekClientProtocol {
        typealias Handler = @Sendable (_ step: Int, _ messages: [AgentWireMessage], _ tools: [AgentToolDefinition], _ thinking: Bool) async throws -> AgentModelTurn
        private let handler: Handler
        private var count = 0
        private(set) var thinkingFlags: [Bool] = []
        private(set) var snapshots: [[AgentWireMessage]] = []

        init(_ handler: @escaping Handler) { self.handler = handler }

        func runAgentToolStep(messages: [AgentWireMessage], tools: [AgentToolDefinition], enableThinking: Bool, maxTokens: Int) async throws -> AgentModelTurn {
            let idx = count
            count += 1
            thinkingFlags.append(enableThinking)
            snapshots.append(messages)
            return try await handler(idx, messages, tools, enableThinking)
        }

        func analyzeViewfinder(imageData: Data, telemetry: CameraTelemetry, capabilities: CameraCapabilityProfile, userIntent: String?, sessionContext: DirectorSessionSnapshot?, isVerificationPass: Bool, selectedSubject: UserSubjectSelection?) async throws -> DirectorDecision {
            DirectorDecision(sceneType: "test", compositionScore: 80, tip: "")
        }
        func generateColorRecipe(imageData: Data, telemetry: CameraTelemetry?, userIntent: String?, enableThinking: Bool) async throws -> ColorRecipe { .identity }
        func refineColorRecipe(currentRecipe: ColorRecipe, conversationHistory: [ChatTurnDTO], userIntent: String, enableThinking: Bool) async throws -> ColorRecipe { currentRecipe }
        func selectBestBurstShot(images: [Data], userIntent: String?) async throws -> BurstSelectionResult { BurstSelectionResult(bestIndex: 0, summary: "", rankings: []) }
        func generateMasterContactSheet(imageData: Data, telemetry: CameraTelemetry, masks: [String], baseRecipe: ColorRecipe) async throws -> MasterContactSheetResult { MasterContactSheetResult(variants: []) }
        func extractFilmDNA(referenceImageData: Data) async throws -> FilmDNARecipe { FilmDNARecipe() }
        func testConnection() async throws -> Bool { true }
    }

    private actor MockBridge: AgentHardwareBridge {
        var actuator: ActuatorMode
        var role: ShootingRole
        var policy: EnvironmentPolicy
        var isRearCamera: Bool
        var capabilities: CameraCapabilityProfile
        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xD9])

        private(set) var moveCalls = 0
        private(set) var scanCalls = 0
        private(set) var configCalls = 0
        private(set) var lastZoom: Double?
        private(set) var lastEV: Double?
        private(set) var lastLUT: String?
        private(set) var comfortCalls = 0
        private(set) var snapshots: [AgentSessionSnapshot] = []
        private var shotSeq = 0
        var onSpeak: (@Sendable (String) async -> Void)?

        init(
            actuator: ActuatorMode = .dockKitGimbal(
                accessoryName: "Insta360 Flow 2 Pro", supportsPan: true, supportsTilt: true, supportsRoll: false,
                currentYawDeg: 0, currentPitchDeg: 0, trackingMode: .automatic
            ),
            role: ShootingRole = .soloGimbal,
            policy: EnvironmentPolicy = .privateStudio,
            isRearCamera: Bool = false,
            capabilities: CameraCapabilityProfile = .iPhone18ProMain
        ) {
            self.actuator = actuator
            self.role = role
            self.policy = policy
            self.isRearCamera = isRearCamera
            self.capabilities = capabilities
        }

        func setOnSpeak(_ cb: (@Sendable (String) async -> Void)?) { self.onSpeak = cb }
        func currentShootingContext() async -> (actuator: ActuatorMode, role: ShootingRole, policy: EnvironmentPolicy, isRearCamera: Bool) { (actuator, role, policy, isRearCamera) }
        func currentTelemetryAndCapabilities() async -> (CameraTelemetry, CameraCapabilityProfile) { (.neutral, capabilities) }
        func observeScene(highRes: Bool) async throws -> (jpegData: Data, telemetry: CameraTelemetry, actuator: ActuatorMode) { (fakeJPEG, .neutral, actuator) }
        func scanEnvironment(whileActingSpeech: String?) async throws -> [AgentScanKeyframe] {
            scanCalls += 1
            return [AgentScanKeyframe(yawDegrees: -55, jpegData: fakeJPEG, note: "窗光"), AgentScanKeyframe(yawDegrees: 0, jpegData: fakeJPEG, note: "正面"), AgentScanKeyframe(yawDegrees: 55, jpegData: fakeJPEG, note: "白墙")]
        }
        func moveCamera(yawDeltaDeg: Double, pitchDeltaDeg: Double, whileActingSpeech: String?) async throws -> AgentMoveResult {
            moveCalls += 1
            return AgentMoveResult(movedByGimbal: actuator.isGimbalConnected, actualYawDeg: yawDeltaDeg, actualPitchDeg: pitchDeltaDeg, jpegData: fakeJPEG, note: "ok")
        }
        func configureCamera(zoomFactor: Double?, evBias: Double?, wbKelvin: Double?, opticalIntent: OpticalIntent?, filmLUTID: String?, aspectRatio: String?, trackingEnabled: Bool?, framingMode: GimbalFramingMode?) async throws -> String {
            configCalls += 1
            lastZoom = zoomFactor
            lastEV = evBias
            lastLUT = filmLUTID
            return "ok"
        }
        func controlStudioLight(mode: StudioLightMode, warmth: StudioLightWarmth, intensity: Double) async throws -> String { "ok" }
        func speakAndDirect(speech: String, expectReply: Bool, waitForReady: Bool, maxWaitSeconds: Double) async throws -> AgentSpeakResult {
            if let onSpeak { await onSpeak(speech) }
            if waitForReady {
                return AgentSpeakResult(heardReply: "关好灯了", triggerReason: "user_ready", latestFrameJPEG: fakeJPEG)
            }
            return AgentSpeakResult(heardReply: expectReply ? "拍人像" : nil)
        }
        func captureShot(planShotID: String?, preSpeech: String?, countdownFrom: Int, style: AgentCaptureStyle, saveRAW: Bool) async throws -> AgentCaptureOutcome {
            shotSeq += 1
            let id = "shot_cap_\(shotSeq)"
            return AgentCaptureOutcome(
                shot: CapturedAgentShot(shotID: id, planShotID: planShotID, phAssetLocalID: "ph_\(id)", recipe: .identity, thumbnailData: Data([1, 2])),
                inspectionJPEG: fakeJPEG
            )
        }
        func playImmediatePostShutterComfort() async { comfortCalls += 1 }
        func interruptSpeechAndWait() async {}
        func onSnapshotUpdated(_ snapshot: AgentSessionSnapshot) async { snapshots.append(snapshot) }
    }

    public static func runAll(_ runner: inout TestRunner) async {
        await runner.runAsync("AgentRuntimeTests.endToEndAutonomousShootParallelOrderingAndDualSpeedThinking") {
            let bridge = MockBridge()
            let client = ScriptedClient { step, _, _, _ in
                switch step {
                case 0:
                    return AgentModelTurn(reasoningContent: "Observe lighting.", toolCalls: [AgentWireToolCall(id: "c0", name: "observe_scene", arguments: ["high_res": false])])
                case 1:
                    return AgentModelTurn(reasoningContent: "Plan + optics + direct.", toolCalls: [
                        AgentWireToolCall(id: "c1a", name: "update_shoot_plan", arguments: [
                            "mission_goal": "窗边暖光人像", "room_notes": "左侧窗光柔和",
                            "shots": .array([.object(["id": "s1", "title": "窗边侧颜", "direction_note": "看窗外"])])
                        ]),
                        AgentWireToolCall(id: "c1b", name: "configure_camera", arguments: ["zoom_factor": 2.0, "film_lut_id": "kodak_portra_400", "tracking_enabled": true, "framing_mode": "left"]),
                        AgentWireToolCall(id: "c1c", name: "speak_and_direct", arguments: ["speech": "把头顶白灯关掉！", "wait_for_ready": true])
                    ])
                case 2:
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "c2a", name: "move_camera", arguments: ["yaw_delta_deg": 12, "pitch_delta_deg": 4, "while_acting_speech": "调角度"]),
                        AgentWireToolCall(id: "c2b", name: "control_studio_light", arguments: ["mode": "screenRing", "warmth": "warm", "intensity": 0.6])
                    ])
                case 3:
                    return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "c3", name: "capture_shot", arguments: ["plan_shot_id": "s1", "pre_speech": "看窗外！", "countdown_from": 3, "style": "candidMotion"])])
                case 4:
                    return AgentModelTurn(reasoningContent: "Blink -> retake.", toolCalls: [AgentWireToolCall(id: "c4", name: "mark_shot_verdict", arguments: [
                        "shot_id": "shot_cap_1", "passed": false, "critique": "刚眨眼了", "spoken_feedback": "光绝了，就眨了下眼，再来一张！"
                    ])])
                case 5:
                    return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "c5", name: "capture_shot", arguments: ["plan_shot_id": "s1", "countdown_from": 3, "style": "candidMotion"])])
                case 6:
                    return AgentModelTurn(reasoningContent: "Sharp & natural.", toolCalls: [AgentWireToolCall(id: "c6", name: "mark_shot_verdict", arguments: [
                        "shot_id": "shot_cap_2", "passed": true, "critique": "稳过", "spoken_feedback": "这张封神！"
                    ])])
                default:
                    return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "c7", name: "finish_shoot", arguments: [
                        "summary_speech": "收工！挑好最绝的一张啦！", "top_shot_ids": .array(["shot_cap_2"])
                    ])])
                }
            }

            let runtime = FuguangAgentRuntime(
                client: client,
                bridge: bridge,
                config: FuguangAgentConfig(visualHighWatermark: 8, visualFoldBatchSize: 5, errorRetryDelayNanoseconds: 0)
            )
            await runtime.startSessionAndWait(initialGoal: "拍窗边人像")

            let snap = await runtime.currentSnapshot
            try assertEqual(snap.phase, .finished)
            try assertEqual(snap.capturedShots.count, 2)
            try assertEqual(snap.passedShots.map(\.shotID), ["shot_cap_2"])
            try assertEqual(snap.rejectedShots.map(\.shotID), ["shot_cap_1"])
            try assertEqual(snap.topShotIDs, ["shot_cap_2"])
            try assertEqual(snap.studioLightMode, .off)
            let comfortCalls = await bridge.comfortCalls
            try assertEqual(comfortCalls, 2)

            let msgs = await runtime.conversationMessages
            let pIdx = try assertNotNil(msgs.firstIndex(where: { $0.toolCalls?.count == 3 }))
            try assertEqual(msgs[pIdx + 1].role, .tool)
            try assertEqual(msgs[pIdx + 1].toolCallID, "c1a")
            try assertEqual(msgs[pIdx + 2].role, .tool)
            try assertEqual(msgs[pIdx + 2].toolCallID, "c1b")
            try assertEqual(msgs[pIdx + 3].role, .tool)
            try assertEqual(msgs[pIdx + 3].toolCallID, "c1c")
            try assertEqual(msgs[pIdx + 4].role, .user)
            try assertEqual(msgs[pIdx + 4].imagePartCount, 1)

            let flags = await client.thinkingFlags
            try assertEqual(flags[0], true)
            try assertEqual(flags[1], true)
            try assertEqual(flags[2], false)
            try assertEqual(flags[3], false)
            try assertEqual(flags[4], true)
            try assertEqual(flags[5], false)
            try assertEqual(flags[6], true)
            try assertEqual(flags[7], false)

            let wire = AgentWireMessage.sanitizedForWireRequest(msgs)
            let lastUserIdx = try assertNotNil(wire.lastIndex(where: { $0.role == .user }))
            for (i, msg) in wire.enumerated() where msg.role == .assistant && i < lastUserIdx {
                try assertNil(msg.reasoningContent)
            }
        }

        await runner.runAsync("AgentRuntimeTests.watermarkBatchVisualCompactionPreservesPrefixUntilEighthFrame") {
            let bridge = MockBridge()
            let client = ScriptedClient { step, _, _, _ in
                if step < 8 {
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "mv_\(step)", name: "move_camera", arguments: [
                            "yaw_delta_deg": .number(Double((step + 1) * 5)),
                            "pitch_delta_deg": 0,
                            "while_acting_speech": .string("转到角度 \(step + 1)")
                        ])
                    ])
                }
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "fin", name: "finish_shoot", arguments: ["summary_speech": "收工", "top_shot_ids": .array([])])])
            }
            let runtime = FuguangAgentRuntime(client: client, bridge: bridge, config: FuguangAgentConfig(visualHighWatermark: 8, visualFoldBatchSize: 5, errorRetryDelayNanoseconds: 0))
            await runtime.startSessionAndWait(initialGoal: "水位压缩")

            let snaps = await client.snapshots
            // Pre-seeded Turn-1 frame counts as visual #1 -> 7 live visuals before step 6, folds oldest 5 at step 7 -> 3 remaining!
            try assertEqual(snaps[6].filter { $0.imagePartCount > 0 }.count, 7)
            try assertEqual(snaps[7].filter { $0.imagePartCount > 0 }.count, 3)
            try assertEqual(snaps[7].filter { $0.textContent.contains("[历史视觉帧 #") }.count, 5)
        }

        await runner.runAsync("AgentRuntimeTests.midBatchBargeInSealsOrphanToolCallsAndDeliversUtterance") {
            let bridge = MockBridge()
            let injected = OneShotFlag()
            let client = ScriptedClient { step, messages, _, _ in
                if step == 0 {
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "batch_speak", name: "speak_and_direct", arguments: ["speech": "准备转镜头"]),
                        AgentWireToolCall(id: "batch_move", name: "move_camera", arguments: ["yaw_delta_deg": 25, "pitch_delta_deg": 0, "while_acting_speech": "向右转"])
                    ])
                }
                let joined = messages.map(\.textContent).joined(separator: "\n")
                try assertTrue(joined.contains("停！别转了，直接收工"))
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "fin", name: "finish_shoot", arguments: ["summary_speech": "好，立刻收工！", "top_shot_ids": .array([])])])
            }
            let runtime = FuguangAgentRuntime(
                client: client,
                bridge: bridge,
                config: FuguangAgentConfig(visualHighWatermark: 8, visualFoldBatchSize: 5, errorRetryDelayNanoseconds: 0)
            )
            let bargeBox = TaskBox()
            await bridge.setOnSpeak { _ in
                if await injected.tryTrip() {
                    let t = Task { await runtime.injectUserUtterance("停！别转了，直接收工") }
                    await bargeBox.set(t)
                    try? await Task.sleep(nanoseconds: 40_000_000)
                }
            }
            await runtime.startSessionAndWait(initialGoal: "打断测试")
            await bargeBox.wait()
            await runtime.waitUntilRunCompletes()

            let moves = await bridge.moveCalls
            try assertEqual(moves, 0)
            let msgs = await runtime.conversationMessages
            let aIdx = try assertNotNil(msgs.firstIndex(where: { $0.toolCalls?.count == 2 }))
            try assertEqual(msgs[aIdx + 1].role, .tool)
            try assertEqual(msgs[aIdx + 1].toolCallID, "batch_speak")
            try assertEqual(msgs[aIdx + 2].role, .tool)
            try assertEqual(msgs[aIdx + 2].toolCallID, "batch_move")
            try assertTrue(msgs[aIdx + 2].textContent.contains("cancelled_by_user"))
            let endSnap = await runtime.currentSnapshot
            try assertEqual(endSnap.phase, .finished)
        }

        await runner.runAsync("AgentRuntimeTests.maxAttemptsCapThreeAndDuplicateLoopBreaker") {
            let bridge = MockBridge()
            let client = ScriptedClient { step, _, _, _ in
                switch step {
                case 0:
                    return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "p0", name: "update_shoot_plan", arguments: [
                        "mission_goal": "重拍上限", "shots": .array([.object(["id": "s1", "title": "特写", "direction_note": "微笑"])])
                    ])])
                case 1: return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "c1", name: "capture_shot", arguments: ["plan_shot_id": "s1"])])
                case 2: return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "v1", name: "mark_shot_verdict", arguments: ["shot_id": "shot_cap_1", "passed": false, "critique": "重来1", "spoken_feedback": "再来"])])
                case 3: return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "c2", name: "capture_shot", arguments: ["plan_shot_id": "s1"])])
                case 4: return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "v2", name: "mark_shot_verdict", arguments: ["shot_id": "shot_cap_2", "passed": false, "critique": "重来2", "spoken_feedback": "再来"])])
                case 5: return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "c3", name: "capture_shot", arguments: ["plan_shot_id": "s1"])])
                case 6: return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "v3", name: "mark_shot_verdict", arguments: ["shot_id": "shot_cap_3", "passed": false, "critique": "偏暗", "spoken_feedback": "挑最好"])])
                case 7: return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "c4", name: "capture_shot", arguments: ["plan_shot_id": "s1"])])
                case 8, 9, 10: return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "dup_\(step)", name: "configure_camera", arguments: ["ev_bias": -0.3])])
                default: return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "fin", name: "finish_shoot", arguments: ["summary_speech": "收工", "top_shot_ids": .array(["shot_cap_3"])])])
                }
            }
            let runtime = FuguangAgentRuntime(
                client: client,
                bridge: bridge,
                config: FuguangAgentConfig(visualHighWatermark: 8, visualFoldBatchSize: 5, errorRetryDelayNanoseconds: 0)
            )
            await runtime.startSessionAndWait(initialGoal: "测上限")

            let snap = await runtime.currentSnapshot
            try assertEqual(snap.capturedShots.count, 3)
            try assertEqual(snap.shot(withID: "shot_cap_3")?.verdictPassed, true)
            try assertEqual(snap.shootPlan?.shot(withID: "s1")?.status, .passed)
            let configCalls = await bridge.configCalls
            try assertEqual(configCalls, 2)
        }

        await runner.runAsync("AgentRuntimeTests.soloProppedPublicSpaceGuardsArgClampingAndJargonSanitizer") {
            let bridge = MockBridge(actuator: .stationaryProp(orientationDegrees: 0), role: .soloPropped, policy: .publicSpace, capabilities: .iPhone16Main)
            let client = ScriptedClient { step, _, _, _ in
                if step == 0 {
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "bad_move", name: "move_camera", arguments: ["yaw_delta_deg": 30, "pitch_delta_deg": 0, "while_acting_speech": "转手机"]),
                        AgentWireToolCall(id: "bad_scan", name: "scan_environment", arguments: ["while_acting_speech": "扫一圈"]),
                        AgentWireToolCall(id: "clamp_cfg", name: "configure_camera", arguments: ["zoom_factor": 3.7, "ev_bias": 9.0, "film_lut_id": "hallucinated_lut", "aspect_ratio": "2.39:1"]),
                        AgentWireToolCall(id: "reset_lut", name: "configure_camera", arguments: ["film_lut_id": "original", "aspect_ratio": "16:9"]),
                        AgentWireToolCall(id: "front_torch", name: "control_studio_light", arguments: ["mode": "rearTorch", "warmth": "warm", "intensity": 0.7])
                    ])
                }
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "fin", name: "finish_shoot", arguments: ["summary_speech": "三分法构图曝光高光ISO色温收工！", "top_shot_ids": .array([])])])
            }
            let runtime = FuguangAgentRuntime(
                client: client,
                bridge: bridge,
                config: FuguangAgentConfig(visualHighWatermark: 8, visualFoldBatchSize: 5, errorRetryDelayNanoseconds: 0)
            )
            await runtime.startSessionAndWait(initialGoal: "咖啡馆自拍")

            let moves = await bridge.moveCalls
            let scans = await bridge.scanCalls
            let lastLUT = await bridge.lastLUT
            let finalSnap = await runtime.currentSnapshot
            let msgs = await runtime.conversationMessages
            try assertEqual(moves, 0)
            try assertEqual(scans, 0)
            try assertEqual(lastLUT, "")
            let clampMsg = try assertNotNil(msgs.first(where: { $0.toolCallID == "clamp_cfg" }))
            try assertTrue(clampMsg.textContent.contains("\"applied_zoom\":2"))
            try assertTrue(clampMsg.textContent.contains("\"applied_ev_bias\":2"))
            try assertTrue(clampMsg.textContent.contains("\"applied_film_lut_id\":null"))
            try assertTrue(clampMsg.textContent.contains("\"applied_aspect_ratio\":null"))
            let torchMsg = try assertNotNil(msgs.first(where: { $0.toolCallID == "front_torch" }))
            try assertTrue(torchMsg.textContent.contains("\"mode\":\"screenRing\""))
            // V6.0: spoken/subtitle text matches model output 1:1 (no silent string mutation); `sanitizeSpokenCopy` stays available for plan fields.
            try assertEqual(finalSnap.wrapSummary, "三分法构图曝光高光ISO色温收工！")
            try assertFalse(PromptBuilder.containsBannedJargon(AgentPromptBuilder.sanitizeSpokenCopy("三分法构图曝光高光ISO色温收工！")))
            try assertEqual(AgentPromptBuilder.allToolDefinitions.map(\.name), AgentToolName.allCases.map(\.rawValue))
            try assertEqual(AgentPromptBuilder.allToolDefinitions.count, 10)
            let aspectEnum = AgentPromptBuilder.toolDefinition(for: .configureCamera).function.parameters["properties"]?["aspect_ratio"]?["enum"]?.arrayValue?.compactMap(\.stringValue)
            try assertEqual(aspectEnum, ["4:3", "16:9", "1:1"])
            try assertEqual(DeepSeekConfiguration().agentTimeout, 15.0)
        }

        await runner.runAsync("AgentRuntimeTests.networkErrorPausesPreservingShotsAndResumeAndContinueRetake") {
            let bridge = MockBridge()
            let client = ScriptedClient { step, _, _, _ in
                switch step {
                case 0: return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "cap1", name: "capture_shot", arguments: [:])])
                case 1: return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "ver1", name: "mark_shot_verdict", arguments: ["shot_id": "shot_cap_1", "passed": true, "critique": "稳过", "spoken_feedback": "好！"])])
                case 2, 3, 4: throw DeepSeekError.timeout
                case 5: return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "fin1", name: "finish_shoot", arguments: ["summary_speech": "恢复收工！", "top_shot_ids": .array(["shot_cap_1"])])])
                default: return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "fin2", name: "finish_shoot", arguments: ["summary_speech": "补拍完成！", "top_shot_ids": .array(["shot_cap_1"])])])
                }
            }
            let runtime = FuguangAgentRuntime(client: client, bridge: bridge, config: FuguangAgentConfig(maxTransientRetries: 2, errorRetryDelayNanoseconds: 0))
            await runtime.startSessionAndWait(initialGoal: "弱网恢复")

            let paused = await runtime.currentSnapshot
            try assertEqual(paused.phase, .paused)
            try assertEqual(paused.capturedShots.count, 1)

            await runtime.resume()
            await runtime.waitUntilRunCompletes()
            let resumedSnap = await runtime.currentSnapshot
            try assertEqual(resumedSnap.phase, .finished)

            await runtime.continueRetake(instruction: "再补一张近景")
            await runtime.waitUntilRunCompletes()
            let retaken = await runtime.currentSnapshot
            try assertEqual(retaken.phase, .finished)
            try assertEqual(retaken.wrapSummary, "补拍完成！")
            try assertEqual(retaken.capturedShots.count, 1)
        }

        await runner.runAsync("AgentRuntimeTests.deepSeekClientRunAgentToolStepWirePayloadAndReasoningStripping") {
            let host = "agent-wire-\(UUID().uuidString.lowercased()).deepseek.test"
            let captured = BodyRecorder()
            AgentSuiteURLProtocol.register(host: host) { request, body in
                captured.append(body)
                let json = """
                {
                  "id": "chatcmpl-agent-1",
                  "model": "deepseek-flash",
                  "choices": [{
                    "index": 0,
                    "finish_reason": "tool_calls",
                    "message": {
                      "role": "assistant",
                      "content": "",
                      "reasoning_content": "Check lighting first.",
                      "tool_calls": [{
                        "id": "call_obs_1",
                        "type": "function",
                        "function": { "name": "observe_scene", "arguments": "{\\"high_res\\":false}" }
                      }]
                    }
                  }]
                }
                """
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(json.utf8))
            }
            defer { AgentSuiteURLProtocol.unregister(host: host) }

            let sessionCfg = URLSessionConfiguration.ephemeral
            sessionCfg.protocolClasses = [AgentSuiteURLProtocol.self]
            let cfg = DeepSeekConfiguration(baseURL: URL(string: "https://\(host)")!)
            try assertEqual(cfg.agentTimeout, 15.0)
            let client = DeepSeekClient(apiKey: "sk-test-agent", configuration: cfg, session: URLSession(configuration: sessionCfg))

            let conversation: [AgentWireMessage] = [
                .system("You are a photographer."),
                .user("Start"),
                .assistant(text: nil, toolCalls: [AgentWireToolCall(id: "old_c", name: "observe_scene", arguments: [:])], reasoningContent: "OLD_REASONING_MUST_BE_STRIPPED"),
                .tool(callID: "old_c", content: "{\"ok\":true}"),
                .user("Latest user frame"),
                .assistant(text: nil, toolCalls: [AgentWireToolCall(id: "cur_c", name: "configure_camera", arguments: [:])], reasoningContent: "CURRENT_REASONING_MUST_STAY"),
                .tool(callID: "cur_c", content: "{\"ok\":true}")
            ]

            let turn1 = try await client.runAgentToolStep(messages: conversation, tools: AgentPromptBuilder.allToolDefinitions, enableThinking: true, maxTokens: 1200)
            try assertEqual(turn1.reasoningContent, "Check lighting first.")
            try assertEqual(turn1.toolCalls.first?.name, "observe_scene")

            _ = try await client.runAgentToolStep(messages: conversation, tools: AgentPromptBuilder.allToolDefinitions, enableThinking: false, maxTokens: 900)

            let bodies = captured.all()
            try assertEqual(bodies.count, 2)

            let req1 = try assertNotNil(JSONSerialization.jsonObject(with: bodies[0]) as? [String: Any])
            try assertEqual(req1["model"] as? String, "deepseek-flash")
            try assertEqual(req1["tool_choice"] as? String, "auto")
            try assertNil(req1["temperature"])
            let toolsArr = try assertNotNil(req1["tools"] as? [[String: Any]])
            try assertEqual(toolsArr.count, 10)
            let thinking1 = try assertNotNil(req1["thinking"] as? [String: Any])
            try assertEqual(thinking1["type"] as? String, "enabled")
            try assertEqual(thinking1["reasoning_effort"] as? String, "low")
            let wireMsgs1 = try assertNotNil(req1["messages"] as? [[String: Any]])
            try assertNil(wireMsgs1[2]["reasoning_content"])
            try assertEqual(wireMsgs1[5]["reasoning_content"] as? String, "CURRENT_REASONING_MUST_STAY")

            let req2 = try assertNotNil(JSONSerialization.jsonObject(with: bodies[1]) as? [String: Any])
            let thinking2 = try assertNotNil(req2["thinking"] as? [String: Any])
            try assertEqual(thinking2["type"] as? String, "disabled")
            try assertEqual(try assertNotNil(req2["temperature"] as? Double), 0.3, accuracy: 0.0001)
            let wireMsgs2 = try assertNotNil(req2["messages"] as? [[String: Any]])
            try assertNil(wireMsgs2[2]["reasoning_content"])
            try assertNil(wireMsgs2[5]["reasoning_content"])
        }

        await runner.runAsync("AgentRuntimeTests.bargeInDuringFinishShootCancelsWrapAndKeepsShooting") {
            let bridge = MockBridge()
            let didInterrupt = OneShotFlag()
            let bargeBox = TaskBox()
            let client = ScriptedClient { step, messages, _, _ in
                switch step {
                case 0:
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "fin_abort", name: "finish_shoot", arguments: ["summary_speech": "收工啦，看看成片吧！", "top_shot_ids": .array([])])
                    ])
                case 1:
                    let text = messages.map(\.textContent).joined(separator: "\n")
                    try assertTrue(text.contains("先别收工，再拍一张"))
                    return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "cap_extra", name: "capture_shot", arguments: [:])])
                default:
                    return AgentModelTurn(toolCalls: [
                        AgentWireToolCall(id: "fin_real", name: "finish_shoot", arguments: ["summary_speech": "补拍完成，这次真收工！", "top_shot_ids": .array(["shot_cap_1"])])
                    ])
                }
            }
            let runtime = FuguangAgentRuntime(
                client: client,
                bridge: bridge,
                config: FuguangAgentConfig(visualHighWatermark: 8, visualFoldBatchSize: 5, errorRetryDelayNanoseconds: 0)
            )
            await bridge.setOnSpeak { speech in
                if speech.contains("收工啦"), await didInterrupt.tryTrip() {
                    let t = Task { await runtime.injectUserUtterance("先别收工，再拍一张") }
                    await bargeBox.set(t)
                    try? await Task.sleep(nanoseconds: 40_000_000)
                }
            }
            await runtime.startSessionAndWait(initialGoal: "测收工打断")
            await bargeBox.wait()
            await runtime.waitUntilRunCompletes()

            let snap = await runtime.currentSnapshot
            try assertEqual(snap.capturedShots.count, 1)
            try assertEqual(snap.phase, .finished)
            try assertEqual(snap.wrapSummary, "补拍完成，这次真收工！")
            let allSnaps = await bridge.snapshots
            let premature = allSnaps.contains { $0.phase == .finished && $0.capturedShots.isEmpty }
            try assertFalse(premature)
        }
    }
}
