import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import FuguangCore

final class AgentRuntimeTests: XCTestCase {

    // MARK: - Deterministic Mock DeepSeek Client & Hardware Bridge

    private actor ScriptedAgentClient: DeepSeekClientProtocol {
        typealias StepHandler = @Sendable (_ callIndex: Int, _ messages: [AgentWireMessage], _ tools: [AgentToolDefinition], _ enableThinking: Bool) async throws -> AgentModelTurn

        private let handler: StepHandler
        private var callCount: Int = 0
        private(set) var recordedThinkingFlags: [Bool] = []
        private(set) var recordedSnapshots: [[AgentWireMessage]] = []

        init(handler: @escaping StepHandler) {
            self.handler = handler
        }

        func runAgentToolStep(
            messages: [AgentWireMessage],
            tools: [AgentToolDefinition],
            enableThinking: Bool,
            maxTokens: Int
        ) async throws -> AgentModelTurn {
            let idx = callCount
            callCount += 1
            recordedThinkingFlags.append(enableThinking)
            recordedSnapshots.append(messages)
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

    private actor MockHardwareBridge: AgentHardwareBridge {
        var actuator: ActuatorMode
        var role: ShootingRole
        var policy: EnvironmentPolicy
        var isRearCamera: Bool
        var capabilities: CameraCapabilityProfile
        var fakeJPEG: Data

        private(set) var moveCallCount = 0
        private(set) var scanCallCount = 0
        private(set) var configureCallCount = 0
        private(set) var lastAppliedZoom: Double?
        private(set) var lastAppliedEV: Double?
        private(set) var lastAppliedLUT: String?
        private(set) var comfortCount = 0
        private(set) var interruptCount = 0
        private(set) var spokenLines: [String] = []
        private(set) var snapshots: [AgentSessionSnapshot] = []
        private var shotSeq = 0

        var onSpeakStart: (@Sendable (String) async -> Void)?

        init(
            actuator: ActuatorMode = .dockKitGimbal(
                accessoryName: "Insta360 Flow 2 Pro",
                supportsPan: true, supportsTilt: true, supportsRoll: false,
                currentYawDeg: 0, currentPitchDeg: 0, trackingMode: .automatic
            ),
            role: ShootingRole = .soloGimbal,
            policy: EnvironmentPolicy = .privateStudio,
            isRearCamera: Bool = false,
            capabilities: CameraCapabilityProfile = .iPhone18ProMain,
            fakeJPEG: Data = Data([0xFF, 0xD8, 0xFF, 0xD9])
        ) {
            self.actuator = actuator
            self.role = role
            self.policy = policy
            self.isRearCamera = isRearCamera
            self.capabilities = capabilities
            self.fakeJPEG = fakeJPEG
        }

        func setOnSpeakStart(_ cb: (@Sendable (String) async -> Void)?) {
            self.onSpeakStart = cb
        }

        func currentShootingContext() async -> (actuator: ActuatorMode, role: ShootingRole, policy: EnvironmentPolicy, isRearCamera: Bool) {
            (actuator, role, policy, isRearCamera)
        }

        func currentTelemetryAndCapabilities() async -> (CameraTelemetry, CameraCapabilityProfile) {
            (.neutral, capabilities)
        }

        func observeScene(highRes: Bool) async throws -> (jpegData: Data, telemetry: CameraTelemetry, actuator: ActuatorMode) {
            (fakeJPEG, .neutral, actuator)
        }

        func scanEnvironment(whileActingSpeech: String?) async throws -> [AgentScanKeyframe] {
            scanCallCount += 1
            return [
                AgentScanKeyframe(yawDegrees: -55, jpegData: fakeJPEG, note: "左侧窗光"),
                AgentScanKeyframe(yawDegrees: 0, jpegData: fakeJPEG, note: "正面"),
                AgentScanKeyframe(yawDegrees: 55, jpegData: fakeJPEG, note: "右侧白墙")
            ]
        }

        func moveCamera(yawDeltaDeg: Double, pitchDeltaDeg: Double, whileActingSpeech: String?) async throws -> AgentMoveResult {
            moveCallCount += 1
            return AgentMoveResult(
                movedByGimbal: actuator.isGimbalConnected,
                actualYawDeg: yawDeltaDeg,
                actualPitchDeg: pitchDeltaDeg,
                jpegData: fakeJPEG,
                note: "moved"
            )
        }

        func configureCamera(
            zoomFactor: Double?, evBias: Double?, wbKelvin: Double?,
            opticalIntent: OpticalIntent?, filmLUTID: String?, aspectRatio: String?,
            trackingEnabled: Bool?, framingMode: GimbalFramingMode?
        ) async throws -> String {
            configureCallCount += 1
            lastAppliedZoom = zoomFactor
            lastAppliedEV = evBias
            lastAppliedLUT = filmLUTID
            return "configured"
        }

        func controlStudioLight(mode: StudioLightMode, warmth: StudioLightWarmth, intensity: Double) async throws -> String {
            "light:\(mode.rawValue)"
        }

        func speakAndDirect(speech: String, expectReply: Bool, waitForReady: Bool, maxWaitSeconds: Double) async throws -> AgentSpeakResult {
            spokenLines.append(speech)
            if let onSpeakStart {
                await onSpeakStart(speech)
            }
            if waitForReady {
                return AgentSpeakResult(heardReply: "关好灯了", interrupted: false, timedOut: false, triggerReason: "user_ready", latestFrameJPEG: fakeJPEG)
            }
            return AgentSpeakResult(heardReply: expectReply ? "拍一组窗边人像" : nil, interrupted: false, timedOut: false)
        }

        func captureShot(planShotID: String?, preSpeech: String?, countdownFrom: Int, style: AgentCaptureStyle, saveRAW: Bool) async throws -> AgentCaptureOutcome {
            shotSeq += 1
            let id = "shot_cap_\(shotSeq)"
            let shot = CapturedAgentShot(
                shotID: id,
                planShotID: planShotID,
                phAssetLocalID: "ph_\(id)",
                recipe: .identity,
                thumbnailData: Data([1, 2, 3])
            )
            return AgentCaptureOutcome(shot: shot, inspectionJPEG: fakeJPEG)
        }

        func playImmediatePostShutterComfort() async { comfortCount += 1 }
        func interruptSpeechAndWait() async { interruptCount += 1 }
        func onSnapshotUpdated(_ snapshot: AgentSessionSnapshot) async { snapshots.append(snapshot) }
    }

    // MARK: - 1. Full Autonomous Shoot + Parallel Ordering + Dual-Speed Thinking

    func testEndToEndAutonomousShootParallelOrderingAndDualSpeedThinking() async throws {
        let bridge = MockHardwareBridge()
        let client = ScriptedAgentClient { step, _, _, _ in
            switch step {
            case 0:
                return AgentModelTurn(
                    reasoningContent: "Observe lighting first.",
                    toolCalls: [AgentWireToolCall(id: "c0", name: "observe_scene", arguments: ["high_res": false])]
                )
            case 1:
                // Parallel 3-tool turn: plan + configure + speak(wait_for_ready) returning a frame
                return AgentModelTurn(
                    reasoningContent: "Set plan, film look, and ask to turn off ceiling light.",
                    toolCalls: [
                        AgentWireToolCall(id: "c1a", name: "update_shoot_plan", arguments: [
                            "mission_goal": "窗边暖光人像",
                            "room_notes": "左侧窗光柔和",
                            "shots": .array([
                                .object(["id": "s1", "title": "窗边侧颜", "direction_note": "看窗外斜下方"])
                            ])
                        ]),
                        AgentWireToolCall(id: "c1b", name: "configure_camera", arguments: [
                            "zoom_factor": 2.0, "film_lut_id": "kodak_portra_400",
                            "tracking_enabled": true, "framing_mode": "left"
                        ]),
                        AgentWireToolCall(id: "c1c", name: "speak_and_direct", arguments: [
                            "speech": "把头顶白灯关掉，站窗边去！", "wait_for_ready": true
                        ])
                    ]
                )
            case 2:
                return AgentModelTurn(toolCalls: [
                    AgentWireToolCall(id: "c2a", name: "move_camera", arguments: [
                        "yaw_delta_deg": 12, "pitch_delta_deg": 4, "while_acting_speech": "我微调一下角度"
                    ]),
                    AgentWireToolCall(id: "c2b", name: "control_studio_light", arguments: [
                        "mode": "screenRing", "warmth": "warm", "intensity": 0.6
                    ])
                ])
            case 3:
                return AgentModelTurn(toolCalls: [
                    AgentWireToolCall(id: "c3", name: "capture_shot", arguments: [
                        "plan_shot_id": "s1", "pre_speech": "看窗外别动！", "countdown_from": 3, "style": "candidMotion"
                    ])
                ])
            case 4:
                return AgentModelTurn(
                    reasoningContent: "Shot 1 blinked — retake with magnetic encouragement.",
                    toolCalls: [
                        AgentWireToolCall(id: "c4", name: "mark_shot_verdict", arguments: [
                            "shot_id": "shot_cap_1", "passed": false,
                            "critique": "刚眨眼了重来一张",
                            "spoken_feedback": "窗光绝了！就差半秒眨了眼，再抓一张封神！"
                        ])
                    ]
                )
            case 5:
                return AgentModelTurn(toolCalls: [
                    AgentWireToolCall(id: "c5", name: "capture_shot", arguments: [
                        "plan_shot_id": "s1", "pre_speech": "眼神放松，来！", "countdown_from": 3, "style": "candidMotion"
                    ])
                ])
            case 6:
                return AgentModelTurn(
                    reasoningContent: "Shot 2 is crisp and glowing.",
                    toolCalls: [
                        AgentWireToolCall(id: "c6", name: "mark_shot_verdict", arguments: [
                            "shot_id": "shot_cap_2", "passed": true,
                            "critique": "眼神自然光线绝美",
                            "spoken_feedback": "绝了！这张直接稳过！"
                        ])
                    ]
                )
            default:
                return AgentModelTurn(toolCalls: [
                    AgentWireToolCall(id: "c7", name: "finish_shoot", arguments: [
                        "summary_speech": "收工！已经把最绝的那张挑好存相册啦！",
                        "top_shot_ids": .array(["shot_cap_2"])
                    ])
                ])
            }
        }

        let runtime = FuguangAgentRuntime(
            client: client,
            bridge: bridge,
            config: FuguangAgentConfig(errorRetryDelayNanoseconds: 0)
        )
        await runtime.startSessionAndWait(initialGoal: "拍窗边人像")

        let snap = await runtime.currentSnapshot
        XCTAssertEqual(snap.phase, .finished)
        XCTAssertEqual(snap.capturedShots.count, 2)
        XCTAssertEqual(snap.passedShots.map(\.shotID), ["shot_cap_2"])
        XCTAssertEqual(snap.rejectedShots.map(\.shotID), ["shot_cap_1"])
        XCTAssertEqual(snap.topShotIDs, ["shot_cap_2"])
        XCTAssertEqual(snap.studioLightMode, .off, "Studio light must auto-turn off on finish")
        let comfortCalls = await bridge.comfortCount
        XCTAssertEqual(comfortCalls, 2)

        // Verify strict parallel tool_calls ordering: assistant([c1a,c1b,c1c]) -> tool(c1a) -> tool(c1b) -> tool(c1c) -> user(image)
        let msgs = await runtime.conversationMessages
        let parallelIdx = try XCTUnwrap(msgs.firstIndex(where: { $0.toolCalls?.count == 3 }))
        XCTAssertEqual(msgs[parallelIdx + 1].role, .tool)
        XCTAssertEqual(msgs[parallelIdx + 1].toolCallID, "c1a")
        XCTAssertEqual(msgs[parallelIdx + 2].role, .tool)
        XCTAssertEqual(msgs[parallelIdx + 2].toolCallID, "c1b")
        XCTAssertEqual(msgs[parallelIdx + 3].role, .tool)
        XCTAssertEqual(msgs[parallelIdx + 3].toolCallID, "c1c")
        XCTAssertEqual(msgs[parallelIdx + 4].role, .user)
        XCTAssertEqual(msgs[parallelIdx + 4].imagePartCount, 1)

        // Verify dual-speed thinking: enabled on initial/planning/capture-inspect, disabled on directing moves!
        let thinkingFlags = await client.recordedThinkingFlags
        XCTAssertEqual(thinkingFlags[0], true)  // initial start
        XCTAssertEqual(thinkingFlags[1], true)  // post-observe before plan
        XCTAssertEqual(thinkingFlags[2], false) // directing move
        XCTAssertEqual(thinkingFlags[3], false) // capture command
        XCTAssertEqual(thinkingFlags[4], true)  // post-capture inspection #1
        XCTAssertEqual(thinkingFlags[5], false) // retake capture command
        XCTAssertEqual(thinkingFlags[6], true)  // post-capture inspection #2
        XCTAssertEqual(thinkingFlags[7], false) // finish wrap

        // Verify request-layer `reasoning_content` stripping: old assistant turns stripped before latest user msg
        let wireSanitized = AgentWireMessage.sanitizedForWireRequest(msgs)
        let lastUserIdx = try XCTUnwrap(wireSanitized.lastIndex(where: { $0.role == .user }))
        for (i, msg) in wireSanitized.enumerated() where msg.role == .assistant && i < lastUserIdx {
            XCTAssertNil(msg.reasoningContent, "Historical assistant reasoning_content before latest user message must be stripped")
        }
    }

    // MARK: - 2. Watermark Batch Visual Compaction (0 Edits at 1..7, Folds Oldest 5 at Frame 8)

    func testWatermarkBatchVisualCompactionPreservesPrefixUntilEighthFrame() async throws {
        let bridge = MockHardwareBridge()
        let client = ScriptedAgentClient { step, _, _, _ in
            if step < 8 {
                return AgentModelTurn(toolCalls: [
                    AgentWireToolCall(id: "mv_\(step)", name: "move_camera", arguments: [
                        "yaw_delta_deg": .number(Double((step + 1) * 5)),
                        "pitch_delta_deg": 0,
                        "while_acting_speech": .string("转到角度 \(step + 1)")
                    ])
                ])
            }
            return AgentModelTurn(toolCalls: [
                AgentWireToolCall(id: "fin", name: "finish_shoot", arguments: [
                    "summary_speech": "看完了！", "top_shot_ids": .array([])
                ])
            ])
        }

        let runtime = FuguangAgentRuntime(
            client: client,
            bridge: bridge,
            config: FuguangAgentConfig(visualHighWatermark: 8, visualFoldBatchSize: 5, errorRetryDelayNanoseconds: 0)
        )
        await runtime.startSessionAndWait(initialGoal: "测视觉水位压缩")

        let snapshots = await client.recordedSnapshots
        // Before step 7's observe (i.e., after 7 visual frames at step 7), all 7 frames still retain pixels (0 prefix edits!)
        let beforeEighthFrameImages = snapshots[7].filter { $0.imagePartCount > 0 }.count
        XCTAssertEqual(beforeEighthFrameImages, 7, "Frames 1..7 must remain untouched for 100% KV-cache hit")

        // After frame 8 arrives (at step 8), oldest 5 were batch-folded -> exactly 3 live image messages remain!
        let afterEighthFrameImages = snapshots[8].filter { $0.imagePartCount > 0 }.count
        XCTAssertEqual(afterEighthFrameImages, 3, "At watermark 8, oldest 5 must fold leaving 3 live visual messages")
        let archivedCount = snapshots[8].filter { $0.textContent.contains("[历史视觉帧 #") }.count
        XCTAssertEqual(archivedCount, 5)
    }

    // MARK: - 3. Mid-Batch Barge-In Orphan Tool-Call Sealing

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

    func testMidBatchBargeInSealsOrphanToolCallsAndDeliversUtterance() async throws {
        let bridge = MockHardwareBridge()
        let didInject = OneShotFlag()
        let client = ScriptedAgentClient { step, messages, _, _ in
            if step == 0 {
                return AgentModelTurn(toolCalls: [
                    AgentWireToolCall(id: "batch_speak", name: "speak_and_direct", arguments: ["speech": "准备转镜头"]),
                    AgentWireToolCall(id: "batch_move", name: "move_camera", arguments: [
                        "yaw_delta_deg": 25, "pitch_delta_deg": 0, "while_acting_speech": "向右转"
                    ])
                ])
            }
            // Step 1 must see BOTH tool responses (batch_speak + sealed batch_move) and the user's barge-in!
            let allText = messages.map(\.textContent).joined(separator: "\n")
            XCTAssertTrue(allText.contains("停！别转了，直接收工"))
            return AgentModelTurn(toolCalls: [
                AgentWireToolCall(id: "fin_barge", name: "finish_shoot", arguments: [
                    "summary_speech": "好，听你的立刻收工！", "top_shot_ids": .array([])
                ])
            ])
        }

        let runtime = FuguangAgentRuntime(
            client: client,
            bridge: bridge,
            config: FuguangAgentConfig(errorRetryDelayNanoseconds: 0)
        )
        let bargeTaskBox = TaskBox()
        await bridge.setOnSpeakStart { _ in
            if await didInject.tryTrip() {
                let t = Task { await runtime.injectUserUtterance("停！别转了，直接收工") }
                await bargeTaskBox.set(t)
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
        }

        await runtime.startSessionAndWait(initialGoal: "测打断封口")
        await bargeTaskBox.wait()
        await runtime.waitUntilRunCompletes()

        let moves = await bridge.moveCallCount
        XCTAssertEqual(moves, 0, "Second tool in batch must NOT execute after barge-in")

        let msgs = await runtime.conversationMessages
        let assistantIdx = try XCTUnwrap(msgs.firstIndex(where: { $0.toolCalls?.count == 2 }))
        XCTAssertEqual(msgs[assistantIdx + 1].role, .tool)
        XCTAssertEqual(msgs[assistantIdx + 1].toolCallID, "batch_speak")
        XCTAssertEqual(msgs[assistantIdx + 2].role, .tool)
        XCTAssertEqual(msgs[assistantIdx + 2].toolCallID, "batch_move")
        XCTAssertTrue(msgs[assistantIdx + 2].textContent.contains("cancelled_by_user"))
        let snap = await runtime.currentSnapshot
        XCTAssertEqual(snap.phase, .finished)
    }

    // MARK: - 4. Per-Shot maxAttempts = 3 Cap & Duplicate-Tool Loop Breaker

    func testMaxAttemptsCapThreeAndDuplicateLoopBreaker() async throws {
        let bridge = MockHardwareBridge()
        let client = ScriptedAgentClient { step, _, _, _ in
            switch step {
            case 0:
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "p0", name: "update_shoot_plan", arguments: [
                    "mission_goal": "暗光重拍上限测试",
                    "shots": .array([.object(["id": "s1", "title": "特写", "direction_note": "微抬下巴"])])
                ])])
            case 1:
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "c1", name: "capture_shot", arguments: ["plan_shot_id": "s1"])])
            case 2:
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "v1", name: "mark_shot_verdict", arguments: [
                    "shot_id": "shot_cap_1", "passed": false, "critique": "重来1", "spoken_feedback": "再来一张"
                ])])
            case 3:
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "c2", name: "capture_shot", arguments: ["plan_shot_id": "s1"])])
            case 4:
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "v2", name: "mark_shot_verdict", arguments: [
                    "shot_id": "shot_cap_2", "passed": false, "critique": "重来2", "spoken_feedback": "再来最后一张"
                ])])
            case 5:
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "c3", name: "capture_shot", arguments: ["plan_shot_id": "s1"])])
            case 6:
                // Attempt 3 rejected by model -> runtime MUST cap & auto-promote to passed!
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "v3", name: "mark_shot_verdict", arguments: [
                    "shot_id": "shot_cap_3", "passed": false, "critique": "还是偏暗", "spoken_feedback": "选最好一张"
                ])])
            case 7:
                // Attempting a 4th capture on s1 must be blocked!
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "c4", name: "capture_shot", arguments: ["plan_shot_id": "s1"])])
            case 8, 9, 10:
                // 3 identical configure_camera calls -> 3rd must trip duplicate-loop breaker!
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "dup_\(step)", name: "configure_camera", arguments: ["ev_bias": -0.3])])
            default:
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "fin", name: "finish_shoot", arguments: [
                    "summary_speech": "收工！", "top_shot_ids": .array(["shot_cap_3"])
                ])])
            }
        }

        let runtime = FuguangAgentRuntime(
            client: client,
            bridge: bridge,
            config: FuguangAgentConfig(errorRetryDelayNanoseconds: 0)
        )
        await runtime.startSessionAndWait(initialGoal: "测上限")

        let snap = await runtime.currentSnapshot
        XCTAssertEqual(snap.capturedShots.count, 3, "4th capture on s1 must be blocked at maxAttempts=3")
        XCTAssertEqual(snap.shot(withID: "shot_cap_3")?.verdictPassed, true, "3rd attempt must be auto-promoted instead of infinite retake")
        XCTAssertEqual(snap.shootPlan?.shot(withID: "s1")?.status, .passed)
        let configs = await bridge.configureCallCount
        XCTAssertEqual(configs, 2, "3rd identical duplicate configure_camera must be blocked before hardware")
    }

    // MARK: - 5. Role & Policy Guards (`soloPropped` + `publicSpace`), Arg Clamping, Jargon Sanitizer & Wire Schema

    func testSoloProppedPublicSpaceGuardsArgClampingAndJargonSanitizer() async throws {
        let bridge = MockHardwareBridge(
            actuator: .stationaryProp(orientationDegrees: 0),
            role: .soloPropped,
            policy: .publicSpace,
            isRearCamera: false,
            capabilities: .iPhone16Main
        )
        let client = ScriptedAgentClient { step, _, _, _ in
            switch step {
            case 0:
                return AgentModelTurn(toolCalls: [
                    AgentWireToolCall(id: "bad_move", name: "move_camera", arguments: [
                        "yaw_delta_deg": 30, "pitch_delta_deg": 0, "while_acting_speech": "转手机"
                    ]),
                    AgentWireToolCall(id: "bad_scan", name: "scan_environment", arguments: [
                        "while_acting_speech": "扫一圈"
                    ]),
                    AgentWireToolCall(id: "clamp_cfg", name: "configure_camera", arguments: [
                        "zoom_factor": 3.7, "ev_bias": 9.0, "film_lut_id": "hallucinated_lut", "aspect_ratio": "2.39:1"
                    ]),
                    AgentWireToolCall(id: "reset_lut", name: "configure_camera", arguments: [
                        "film_lut_id": "original", "aspect_ratio": "16:9"
                    ]),
                    AgentWireToolCall(id: "front_torch", name: "control_studio_light", arguments: [
                        "mode": "rearTorch", "warmth": "warm", "intensity": 0.7
                    ])
                ])
            default:
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "fin", name: "finish_shoot", arguments: [
                    "summary_speech": "三分法构图曝光高光ISO色温收工！", "top_shot_ids": .array([])
                ])])
            }
        }

        let runtime = FuguangAgentRuntime(
            client: client,
            bridge: bridge,
            config: FuguangAgentConfig(errorRetryDelayNanoseconds: 0)
        )
        await runtime.startSessionAndWait(initialGoal: "咖啡馆靠桌自拍")

        let moves = await bridge.moveCallCount
        let scans = await bridge.scanCallCount
        let lut = await bridge.lastAppliedLUT
        XCTAssertEqual(moves, 0, "soloPropped MUST block move_camera")
        XCTAssertEqual(scans, 0, "publicSpace MUST block scan_environment")
        XCTAssertEqual(lut, "", "\"original\" film_lut_id must normalize to \"\" for Original reset")

        let msgs = await runtime.conversationMessages
        let clampToolMsg = try XCTUnwrap(msgs.first(where: { $0.toolCallID == "clamp_cfg" }))
        XCTAssertTrue(clampToolMsg.textContent.contains("\"applied_zoom\":2"))
        XCTAssertTrue(clampToolMsg.textContent.contains("\"applied_ev_bias\":2"))
        XCTAssertTrue(clampToolMsg.textContent.contains("\"applied_film_lut_id\":null"))
        XCTAssertTrue(clampToolMsg.textContent.contains("\"applied_aspect_ratio\":null"))
        let torchToolMsg = try XCTUnwrap(msgs.first(where: { $0.toolCallID == "front_torch" }))
        XCTAssertTrue(torchToolMsg.textContent.contains("\"mode\":\"screenRing\""), "rearTorch on front camera must resolve to screenRing")

        let snap = await runtime.currentSnapshot
        XCTAssertFalse(PromptBuilder.containsBannedJargon(snap.wrapSummary ?? ""))
        XCTAssertEqual(AgentPromptBuilder.allToolDefinitions.map(\.name), AgentToolName.allCases.map(\.rawValue))
        XCTAssertEqual(AgentPromptBuilder.allToolDefinitions.count, 10)
        let cfgSchema = AgentPromptBuilder.toolDefinition(for: .configureCamera)
        let aspectEnum = cfgSchema.function.parameters["properties"]?["aspect_ratio"]?["enum"]?.arrayValue?.compactMap(\.stringValue)
        XCTAssertEqual(aspectEnum, ["4:3", "16:9", "1:1"])
    }

    // MARK: - 6. Network Error Retry + Graceful `.paused` Preserving All Shots + `continueRetake`

    func testNetworkErrorPausesPreservingShotsAndResumeAndContinueRetakeWork() async throws {
        let bridge = MockHardwareBridge()
        let client = ScriptedAgentClient { step, _, _, _ in
            switch step {
            case 0:
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "cap1", name: "capture_shot", arguments: [:])])
            case 1:
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "ver1", name: "mark_shot_verdict", arguments: [
                    "shot_id": "shot_cap_1", "passed": true, "critique": "稳过", "spoken_feedback": "不错！"
                ])])
            case 2, 3, 4:
                // Exceeds maxTransientRetries = 2 -> pauses cleanly preserving shot_cap_1!
                throw DeepSeekError.timeout
            case 5:
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "fin1", name: "finish_shoot", arguments: [
                    "summary_speech": "恢复收工！", "top_shot_ids": .array(["shot_cap_1"])
                ])])
            default:
                return AgentModelTurn(toolCalls: [AgentWireToolCall(id: "fin2", name: "finish_shoot", arguments: [
                    "summary_speech": "补拍完成！", "top_shot_ids": .array(["shot_cap_1"])
                ])])
            }
        }

        let runtime = FuguangAgentRuntime(
            client: client,
            bridge: bridge,
            config: FuguangAgentConfig(maxTransientRetries: 2, errorRetryDelayNanoseconds: 0)
        )
        await runtime.startSessionAndWait(initialGoal: "弱网恢复测试")

        let pausedSnap = await runtime.currentSnapshot
        XCTAssertEqual(pausedSnap.phase, .paused, "Persistent network failure must pause cleanly")
        XCTAssertEqual(pausedSnap.capturedShots.count, 1, "Captured shots MUST be preserved on pause")

        await runtime.resume()
        await runtime.waitUntilRunCompletes()
        let finishedSnap = await runtime.currentSnapshot
        XCTAssertEqual(finishedSnap.phase, .finished)
        XCTAssertEqual(finishedSnap.capturedShots.count, 1)

        await runtime.continueRetake(instruction: "再补拍一张近景")
        await runtime.waitUntilRunCompletes()
        let retakenSnap = await runtime.currentSnapshot
        XCTAssertEqual(retakenSnap.phase, .finished)
        XCTAssertEqual(retakenSnap.wrapSummary, "补拍完成！")
        XCTAssertEqual(retakenSnap.capturedShots.count, 1)
    }

    // MARK: - 7. DeepSeekClient.runAgentToolStep Wire Payload & Request-Layer Reasoning Stripping

    private final class AgentMockURLProtocol: URLProtocol, @unchecked Sendable {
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

    func testDeepSeekClientRunAgentToolStepWirePayloadAndReasoningStripping() async throws {
        let host = "agent-wire-\(UUID().uuidString.lowercased()).deepseek.test"
        let captured = BodyRecorder()
        AgentMockURLProtocol.register(host: host) { request, body in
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
        defer { AgentMockURLProtocol.unregister(host: host) }

        let sessionCfg = URLSessionConfiguration.ephemeral
        sessionCfg.protocolClasses = [AgentMockURLProtocol.self]
        let cfg = DeepSeekConfiguration(baseURL: URL(string: "https://\(host)")!)
        XCTAssertEqual(cfg.agentTimeout, 15.0)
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

        // 1) Thinking enabled -> omits temperature, sets thinking.enabled + low, strips ONLY old reasoning_content
        let turn1 = try await client.runAgentToolStep(
            messages: conversation,
            tools: AgentPromptBuilder.allToolDefinitions,
            enableThinking: true,
            maxTokens: 1200
        )
        XCTAssertEqual(turn1.reasoningContent, "Check lighting first.")
        XCTAssertEqual(turn1.toolCalls.first?.name, "observe_scene")

        // 2) Thinking disabled -> sets thinking.disabled + temperature 0.3
        _ = try await client.runAgentToolStep(
            messages: conversation,
            tools: AgentPromptBuilder.allToolDefinitions,
            enableThinking: false,
            maxTokens: 900
        )

        let bodies = captured.all()
        XCTAssertEqual(bodies.count, 2)

        let req1 = try XCTUnwrap(JSONSerialization.jsonObject(with: bodies[0]) as? [String: Any])
        XCTAssertEqual(req1["model"] as? String, "deepseek-flash")
        XCTAssertEqual(req1["tool_choice"] as? String, "auto")
        XCTAssertNil(req1["temperature"], "temperature MUST be omitted when enableThinking == true")
        let toolsArr = try XCTUnwrap(req1["tools"] as? [[String: Any]])
        XCTAssertEqual(toolsArr.count, 10)
        let thinking1 = try XCTUnwrap(req1["thinking"] as? [String: Any])
        XCTAssertEqual(thinking1["type"] as? String, "enabled")
        XCTAssertEqual(thinking1["reasoning_effort"] as? String, "low")
        let wireMsgs1 = try XCTUnwrap(req1["messages"] as? [[String: Any]])
        XCTAssertNil(wireMsgs1[2]["reasoning_content"], "Historical reasoning_content BEFORE latest user message must be stripped")
        XCTAssertEqual(wireMsgs1[5]["reasoning_content"] as? String, "CURRENT_REASONING_MUST_STAY", "Active reasoning_content AFTER latest user message must stay")

        let req2 = try XCTUnwrap(JSONSerialization.jsonObject(with: bodies[1]) as? [String: Any])
        let thinking2 = try XCTUnwrap(req2["thinking"] as? [String: Any])
        XCTAssertEqual(thinking2["type"] as? String, "disabled")
        XCTAssertEqual(try XCTUnwrap(req2["temperature"] as? Double), 0.3, accuracy: 0.0001)
        let wireMsgs2 = try XCTUnwrap(req2["messages"] as? [[String: Any]])
        XCTAssertNil(wireMsgs2[2]["reasoning_content"], "thinking: disabled must strip historical reasoning_content")
        XCTAssertNil(wireMsgs2[5]["reasoning_content"], "thinking: disabled must strip ALL reasoning_content including latest assistant turn")
    }

    func testBargeInDuringFinishShootCancelsWrapAndKeepsShooting() async throws {
        let bridge = MockHardwareBridge()
        let didInterruptFinish = OneShotFlag()
        let bargeBox = TaskBox()
        let client = ScriptedAgentClient { step, messages, _, _ in
            switch step {
            case 0:
                return AgentModelTurn(toolCalls: [
                    AgentWireToolCall(id: "fin_abort", name: "finish_shoot", arguments: [
                        "summary_speech": "收工啦，看看成片吧！", "top_shot_ids": .array([])
                    ])
                ])
            case 1:
                let text = messages.map(\.textContent).joined(separator: "\n")
                XCTAssertTrue(text.contains("先别收工，再拍一张"))
                return AgentModelTurn(toolCalls: [
                    AgentWireToolCall(id: "cap_extra", name: "capture_shot", arguments: [:])
                ])
            default:
                return AgentModelTurn(toolCalls: [
                    AgentWireToolCall(id: "fin_real", name: "finish_shoot", arguments: [
                        "summary_speech": "补拍完成，这次真收工！", "top_shot_ids": .array(["shot_cap_1"])
                    ])
                ])
            }
        }

        let runtime = FuguangAgentRuntime(client: client, bridge: bridge, config: FuguangAgentConfig(errorRetryDelayNanoseconds: 0))
        await bridge.setOnSpeakStart { speech in
            if speech.contains("收工啦"), await didInterruptFinish.tryTrip() {
                let t = Task { await runtime.injectUserUtterance("先别收工，再拍一张") }
                await bargeBox.set(t)
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
        }

        await runtime.startSessionAndWait(initialGoal: "测收工打断")
        await bargeBox.wait()
        await runtime.waitUntilRunCompletes()

        let snap = await runtime.currentSnapshot
        XCTAssertEqual(snap.capturedShots.count, 1, "Barge-in during finish_shoot must let extra capture run")
        XCTAssertEqual(snap.phase, .finished)
        XCTAssertEqual(snap.wrapSummary, "补拍完成，这次真收工！")
        let allSnaps = await bridge.snapshots
        // Verify we NEVER emitted `.finished` with the aborted wrap summary before capturing!
        let prematureFinish = allSnaps.contains { $0.phase == .finished && $0.capturedShots.isEmpty }
        XCTAssertFalse(prematureFinish, "Interrupted finish_shoot must NOT emit premature .finished snapshot")
    }

    private final class BodyRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Data] = []
        func append(_ data: Data) { lock.lock(); items.append(data); lock.unlock() }
        func all() -> [Data] { lock.lock(); defer { lock.unlock() }; return items }
    }
}
