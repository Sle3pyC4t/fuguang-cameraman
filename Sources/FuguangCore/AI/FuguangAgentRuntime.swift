import Foundation

/// Lean configuration for `FuguangAgentRuntime` (injectable for deterministic fast unit tests).
public struct FuguangAgentConfig: Sendable, Equatable {
    public var maxTurnsPerRun: Int
    /// Watermark KV-cache threshold (`V6.1`): keep up to 3 live 21KB visual messages untouched,
    /// then batch-fold the oldest `visualFoldBatchSize` (2) into concise text summaries (`<= 45KB` max request).
    public var visualHighWatermark: Int
    public var visualFoldBatchSize: Int
    /// Maximum consecutive transient network retries before gracefully pausing (preserving all shots).
    public var maxTransientRetries: Int
    public var maxConsecutiveDuplicateTools: Int
    public var maxTokensPerStep: Int
    public var errorRetryDelayNanoseconds: UInt64

    public init(
        maxTurnsPerRun: Int = 45,
        visualHighWatermark: Int = 3,
        visualFoldBatchSize: Int = 2,
        maxTransientRetries: Int = 2,
        maxConsecutiveDuplicateTools: Int = 3,
        maxTokensPerStep: Int = 1400,
        errorRetryDelayNanoseconds: UInt64 = 350_000_000
    ) {
        self.maxTurnsPerRun = max(1, maxTurnsPerRun)
        self.visualHighWatermark = max(2, visualHighWatermark)
        self.visualFoldBatchSize = min(max(1, visualFoldBatchSize), max(1, self.visualHighWatermark - 1))
        self.maxTransientRetries = max(0, maxTransientRetries)
        self.maxConsecutiveDuplicateTools = max(2, maxConsecutiveDuplicateTools)
        self.maxTokensPerStep = max(128, maxTokensPerStep)
        self.errorRetryDelayNanoseconds = errorRetryDelayNanoseconds
    }
}

/// Lean OpenAI-Swarm-pattern continuous Vision + Tool-Calling autonomous photography runtime.
///
/// Enforces all 4 V4.0 production invariants:
/// 1. Strict parallel `tool_calls` ordering: all `K` `role: "tool"` responses contiguously BEFORE
///    one batched `role: "user"` multimodal observation message.
/// 2. Watermark batch visual compaction: zero prefix edits until reaching 8 live visual messages,
///    then batch-folding the oldest 5 into key-fact summaries for maximal KV-cache hits.
/// 3. Barge-in orphan tool-call sealing (`generationID` + `activeTurnTask` cancel + synthetic
///    `cancelled_by_user` responses for every unexecuted call; never aborts mid-physical-shutter).
/// 4. Dual-speed thinking (enabled only for initial plan / scan / post-capture inspection), per-shot
///    `maxAttempts = 3` cap, deterministic arg clamping, and `.paused` recovery preserving all shots.
public actor FuguangAgentRuntime {
    internal struct VisualRecord: Sendable {
        let messageIndex: Int
        let sequence: Int
        var summary: String
    }

    internal struct ToolOutcome: Sendable {
        var json: String
        var visualParts: [DeepSeekContentPart] = []
        var visualSummary: String?
        var needsThinkingNext: Bool = false
        var finishedShoot: Bool = false
    }

    internal let client: any DeepSeekClientProtocol
    internal let bridge: any AgentHardwareBridge
    internal let config: FuguangAgentConfig

    internal var messages: [AgentWireMessage] = []
    internal var liveVisuals: [VisualRecord] = []
    internal var visualSeq: Int = 0
    internal var snapshot: AgentSessionSnapshot = .idle()

    internal var activeTurnTask: Task<Void, Never>?
    internal var generationID: UInt64 = 0
    internal var isPaused: Bool = false
    internal var isCapturingShutter: Bool = false
    internal var isHandlingInstantCapture: Bool = false
    internal var nextStepNeedsThinking: Bool = true

    internal var pendingBargeIns: [String] = []
    internal var turnsInRun: Int = 0
    internal var consecutiveErrors: Int = 0
    internal var consecutiveTextTurns: Int = 0
    internal var recentSignatures: [String] = []
    internal var lastCapturedShotID: String?
    internal var lastSpokenDirectionText: String = ""
    internal var consecutiveSpeakWithoutCaptureCount: Int = 0

    public init(
        client: any DeepSeekClientProtocol,
        bridge: any AgentHardwareBridge,
        config: FuguangAgentConfig = FuguangAgentConfig()
    ) {
        self.client = client
        self.bridge = bridge
        self.config = config
    }

    // MARK: - Inspection Accessors

    public var currentSnapshot: AgentSessionSnapshot { snapshot }
    public var conversationMessages: [AgentWireMessage] { messages }
    public var activeVisualMessageCount: Int { messages.filter { $0.imagePartCount > 0 }.count }

    // MARK: - Session Lifecycle Controls

    public func startSession(initialGoal: String? = nil, preserveSessionState: Bool = false) async {
        await cancelActiveRun(interruptHardware: true)

        let preservedShots = preserveSessionState ? snapshot.capturedShots : []
        let preservedPlan = preserveSessionState ? snapshot.shootPlan : nil
        let preservedTopIDs = preserveSessionState ? snapshot.topShotIDs : []
        let preservedLookLabel = preserveSessionState ? snapshot.activeLookLabel : nil
        let preservedLastShotID = preserveSessionState ? lastCapturedShotID : nil

        let ctx = await bridge.currentShootingContext()
        let (fallbackTelemetry, capabilities) = await bridge.currentTelemetryAndCapabilities()
        let trimmedGoal = initialGoal?.trimmingCharacters(in: .whitespacesAndNewlines)

        // Pre-seed Turn 1 with a compact 448px (~20–30KB) live frame so the Agent sees the real scene immediately.
        let initialObs = try? await bridge.observeScene(highRes: false)
        let telemetry = initialObs?.telemetry ?? fallbackTelemetry
        let activeActuator = initialObs?.actuator ?? ctx.actuator
        let initialJPEG = initialObs?.jpegData ?? Data()
        let hasInitialFrame = !initialJPEG.isEmpty

        let startText = AgentPromptBuilder.formatSessionStartMessage(
            initialGoal: trimmedGoal,
            actuator: activeActuator,
            role: ctx.role,
            policy: ctx.policy,
            isRearCamera: ctx.isRearCamera,
            telemetry: telemetry,
            capabilities: capabilities,
            hasInitialFrame: hasInitialFrame,
            preservedPlan: preservedPlan,
            preservedShots: preservedShots
        )

        liveVisuals = []
        visualSeq = 0
        let openingUserMessage: AgentWireMessage
        if hasInitialFrame {
            let (part, kb) = makeAgentFastImagePart(initialJPEG)
            visualSeq = 1
            openingUserMessage = .user(parts: [.text(startText), part])
            liveVisuals.append(VisualRecord(messageIndex: 1, sequence: 1, summary: "首帧实时画面（\(kb)KB）"))
        } else {
            openingUserMessage = .user(startText)
        }

        messages = [
            .system(AgentPromptBuilder.systemPrompt),
            openingUserMessage
        ]
        pendingBargeIns = []
        isPaused = false
        nextStepNeedsThinking = true
        turnsInRun = 0
        consecutiveErrors = 0
        consecutiveTextTurns = 0
        recentSignatures = []
        lastCapturedShotID = preservedLastShotID
        lastSpokenDirectionText = ""
        consecutiveSpeakWithoutCaptureCount = 0

        snapshot = AgentSessionSnapshot(
            phase: .thinking,
            actuatorMode: activeActuator,
            shootingRole: ctx.role,
            environmentPolicy: ctx.policy,
            isRearCameraBlindMode: ctx.isRearCamera && ctx.role != .handheldPhotographer,
            shootPlan: preservedPlan,
            latestHeardText: (trimmedGoal?.isEmpty == false) ? trimmedGoal : nil,
            capturedShots: preservedShots,
            topShotIDs: preservedTopIDs,
            activeLookLabel: preservedLookLabel
        )
        FuguangLog.info(
            "Agent session started (role: \(ctx.role.rawValue), actuator: \(activeActuator), policy: \(ctx.policy.rawValue), rear: \(ctx.isRearCamera), preSeededFrame: \(hasInitialFrame), preservedShots: \(preservedShots.count))",
            category: .agent
        )
        await publishSnapshot()
        launchLoop()
    }

    public func startSessionAndWait(initialGoal: String? = nil, preserveSessionState: Bool = false) async {
        await startSession(initialGoal: initialGoal, preserveSessionState: preserveSessionState)
        await waitUntilRunCompletes()
    }

    public func waitUntilRunCompletes() async {
        while let task = activeTurnTask {
            await task.value
        }
    }

    /// Interrupts active TTS / HTTP / mid-tool batch immediately (never corrupting `tool_call_id`
    /// pairing or an in-progress physical shutter) and feeds user barge-in into the continuous session.
    public func injectUserUtterance(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        snapshot.latestHeardText = trimmed
        snapshot.activeCountdown = nil
        snapshot.humanMoveDirection = nil
        snapshot.humanMoveHint = nil
        await publishSnapshot()

        if messages.isEmpty {
            await startSession(initialGoal: trimmed)
            return
        }

        pendingBargeIns.append(trimmed)
        lastSpokenDirectionText = ""
        consecutiveSpeakWithoutCaptureCount = 0

        if isCapturingShutter { return }

        switch snapshot.phase {
        case .thinking, .speaking, .listening, .waitingForUser:
            await cancelActiveRun(interruptHardware: true)
            sealOrphanToolCalls(status: "cancelled_by_user")
            isPaused = false
            nextStepNeedsThinking = false
            launchLoop()
        case .movingCamera, .scanning:
            await bridge.interruptSpeechAndWait()
        case .paused:
            await resume()
        case .finished, .idle, .error:
            await continueRetake(instruction: nil)
        case .capturing:
            break
        }
    }

    public func pause() async {
        isPaused = true
        let pauseGen = await cancelActiveRun(interruptHardware: true)
        guard isPaused, generationID == pauseGen else { return }
        sealOrphanToolCalls(status: "paused_by_user")
        snapshot.phase = .paused
        snapshot.activeCountdown = nil
        snapshot.humanMoveDirection = nil
        snapshot.humanMoveHint = nil
        await publishSnapshot()
    }

    public func resume() async {
        guard !messages.isEmpty else { await startSession(initialGoal: nil); return }
        guard activeTurnTask == nil else { return }

        isPaused = false
        consecutiveErrors = 0
        consecutiveTextTurns = 0
        sealOrphanToolCalls(status: "resumed")
        await refreshContextIntoSnapshot()
        snapshot.phase = .thinking
        await publishSnapshot()

        if pendingBargeIns.isEmpty {
            await appendContextUserTurn("[会话恢复] 用户点击了继续拍摄，请衔接刚才的进度继续指挥。")
        }
        launchLoop()
    }

    public func stop() async {
        isPaused = false
        pendingBargeIns.removeAll()
        let stopGen = await cancelActiveRun(interruptHardware: true)
        guard generationID == stopGen else { return }
        sealOrphanToolCalls(status: "stopped_by_user")
        _ = try? await bridge.controlStudioLight(mode: .off, warmth: snapshot.studioLightWarmth, intensity: 0.0)
        guard generationID == stopGen else { return }
        await refreshContextIntoSnapshot()
        snapshot.studioLightMode = .off
        snapshot.studioLightIntensity = 0.0
        snapshot.phase = .idle
        snapshot.activeCountdown = nil
        snapshot.humanMoveDirection = nil
        snapshot.humanMoveHint = nil
        await publishSnapshot()
    }

    public func continueRetake(instruction: String? = nil) async {
        guard !messages.isEmpty else { await startSession(initialGoal: instruction); return }
        await cancelActiveRun(interruptHardware: true)
        sealOrphanToolCalls(status: "retake_started")

        isPaused = false
        turnsInRun = 0
        consecutiveErrors = 0
        consecutiveTextTurns = 0
        recentSignatures.removeAll()
        lastSpokenDirectionText = ""
        consecutiveSpeakWithoutCaptureCount = 0
        nextStepNeedsThinking = true

        let trimmed = instruction?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            snapshot.latestHeardText = trimmed
            await appendContextUserTurn("[继续补拍] 用户希望继续补拍调整：「\(trimmed)」。请结合刚才拍过的照片与光线立刻给出更惊艳的新方案！")
        } else if pendingBargeIns.isEmpty {
            await appendContextUserTurn("[继续补拍] 用户点击了继续补拍。请自信回应并立刻看画面带拍更出彩的一张！")
        }

        snapshot.wrapSummary = nil
        snapshot.activeCountdown = nil
        snapshot.humanMoveDirection = nil
        snapshot.humanMoveHint = nil
        snapshot.phase = .thinking
        await publishSnapshot()
        launchLoop()
    }

    // MARK: - Core Swarm Loop

    @discardableResult
    internal func cancelActiveRun(interruptHardware: Bool) async -> UInt64 {
        generationID &+= 1
        let gen = generationID
        let prior = activeTurnTask
        activeTurnTask = nil
        if !isCapturingShutter {
            prior?.cancel()
            if interruptHardware { await bridge.interruptSpeechAndWait() }
        }
        if let prior { await prior.value }
        return gen
    }

    internal func launchLoop() {
        generationID &+= 1
        let gen = generationID
        activeTurnTask = Task { [weak self] in
            guard let self else { return }
            await self.runLoop(generation: gen)
        }
    }

    internal func isActive(_ gen: UInt64) -> Bool {
        gen == generationID && !Task.isCancelled && !isPaused
    }

    private func runLoop(generation gen: UInt64) async {
        defer { if gen == generationID { activeTurnTask = nil } }

        while isActive(gen) {
            if turnsInRun >= config.maxTurnsPerRun {
                await wrapGracefully(summary: snapshot.capturedShots.isEmpty
                    ? "这一轮先到这儿，随时点继续我接着带你拍！"
                    : "这一轮拍够啦，先看挑出来的成片，想补拍随时喊我！")
                return
            }

            await drainPendingBargeInsIfNeeded()
            guard isActive(gen) else { return }

            await refreshContextIntoSnapshot()
            snapshot.phase = .thinking
            await publishSnapshot()
            FuguangLog.debug(
                "Agent turn \(turnsInRun + 1)/\(config.maxTurnsPerRun) (thinking: \(nextStepNeedsThinking), messages: \(messages.count), visuals: \(liveVisuals.count))",
                category: .agent
            )

            let turn: AgentModelTurn
            do {
                turn = try await client.runAgentToolStep(
                    messages: messages,
                    tools: AgentPromptBuilder.allToolDefinitions,
                    enableThinking: nextStepNeedsThinking,
                    maxTokens: config.maxTokensPerStep
                )
            } catch is CancellationError {
                return
            } catch let e as DeepSeekError where e == .cancelled {
                return
            } catch {
                guard isActive(gen) else { return }
                if await handleStepError(error, generation: gen) { continue }
                return
            }

            guard isActive(gen) else { return }
            consecutiveErrors = 0
            nextStepNeedsThinking = false
            turnsInRun += 1
            snapshot.turnCount += 1
            messages.append(turn.asAssistantMessage())

            if turn.toolCalls.isEmpty {
                if await handleTextOnlyTurn(turn.assistantText, generation: gen) { continue }
                return
            }
            consecutiveTextTurns = 0

            // Invariant 1: execute all `K` tool calls, append all `K` `role: "tool"` messages contiguously FIRST.
            var batchVisualParts: [DeepSeekContentPart] = []
            var batchSummaries: [String] = []
            var didFinish = false

            for (idx, call) in turn.toolCalls.enumerated() {
                if !isActive(gen) || !pendingBargeIns.isEmpty {
                    // Invariant 3: seal every remaining unexecuted `tool_call_id` before exiting or draining barge-in.
                    let remainingCount = turn.toolCalls.count - idx
                    FuguangLog.info(
                        "Agent barge-in sealed \(remainingCount) unexecuted tool call(s) mid-batch",
                        category: .agent
                    )
                    for remaining in turn.toolCalls[idx...] {
                        messages.append(.tool(callID: remaining.id, content: compactJSON([
                            "ok": false, "status": "cancelled_by_user"
                        ])))
                    }
                    break
                }

                let outcome = await executeTool(call, generation: gen)
                messages.append(.tool(callID: call.id, content: outcome.json))
                if !outcome.visualParts.isEmpty { batchVisualParts.append(contentsOf: outcome.visualParts) }
                if let summary = outcome.visualSummary { batchSummaries.append(summary) }
                if outcome.needsThinkingNext { nextStepNeedsThinking = true }
                if outcome.finishedShoot {
                    didFinish = true
                    for remaining in turn.toolCalls[(idx + 1)...] {
                        messages.append(.tool(callID: remaining.id, content: compactJSON([
                            "ok": false, "status": "finished"
                        ])))
                    }
                    break
                }
            }

            if didFinish { return }
            guard isActive(gen) else { return }

            if !batchVisualParts.isEmpty {
                await appendBatchedVisualObservation(parts: batchVisualParts, summaries: batchSummaries)
            }
        }
    }

    // MARK: - Watermark Batch Visual Compaction & Hygiene

    internal func appendBatchedVisualObservation(parts: [DeepSeekContentPart], summaries: [String]) async {
        visualSeq += 1
        let header = await buildWorkingMemoryHeader()
        let summaryText = summaries.isEmpty ? "现场画面" : summaries.joined(separator: "；")
        var textBlock = "\(header)\n\n[视觉观察 #\(visualSeq) · \(summaryText)]"
        if !pendingBargeIns.isEmpty {
            let bargeText = pendingBargeIns.joined(separator: "；")
            pendingBargeIns.removeAll()
            textBlock += "\n\n[用户插话/指令] \(bargeText)\n请立刻接住用户的话并结合上方最新画面调整！"
        }

        let msgIdx = messages.count
        messages.append(.user(parts: [.text(textBlock)] + parts))
        liveVisuals.append(VisualRecord(messageIndex: msgIdx, sequence: visualSeq, summary: summaryText))

        // Invariant 2: Watermark batch folding — ZERO prefix edits until reaching high watermark (8),
        // then fold the oldest 5 in one batch preserving room-light & verdict conclusions.
        if liveVisuals.count >= config.visualHighWatermark {
            let foldCount = min(config.visualFoldBatchSize, max(1, liveVisuals.count - 1))
            let roomNote = (snapshot.shootPlan?.roomNotes.isEmpty == false)
                ? " | 房间光线：\(snapshot.shootPlan!.roomNotes)" : ""
            for record in liveVisuals.prefix(foldCount) where record.messageIndex < messages.count {
                let preservedLines = messages[record.messageIndex].textContent
                    .split(separator: "\n", omittingEmptySubsequences: true)
                    .map(String.init)
                    .filter { $0.contains("[会话开始]") || $0.contains("[会话续接]") || $0.contains("[用户插话/指令]") }
                let preservedSuffix = preservedLines.isEmpty ? "" : "\n" + preservedLines.joined(separator: "\n")
                messages[record.messageIndex] = .user(
                    "[历史视觉帧 #\(record.sequence) 已归档：\(record.summary)\(roomNote)]\(preservedSuffix)"
                )
            }
            liveVisuals.removeFirst(foldCount)
            FuguangLog.info(
                "Watermark compaction folded \(foldCount) visual frame(s); \(liveVisuals.count) live remaining",
                category: .agent
            )
        }
    }

    private func handleTextOnlyTurn(_ rawText: String?, generation gen: UInt64) async -> Bool {
        consecutiveTextTurns += 1
        let clean = (rawText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        FuguangLog.info(
            "Agent text-only turn #\(consecutiveTextTurns): \"\(Self.previewText(clean, limit: 80))\"",
            category: .agent
        )
        if !clean.isEmpty {
            snapshot.latestSubtitle = clean
            snapshot.phase = .speaking
            await publishSnapshot()
            let res = try? await bridge.speakAndDirect(
                speech: clean,
                expectReply: consecutiveTextTurns < 2,
                waitForReady: false,
                maxWaitSeconds: 0
            )
            guard isActive(gen) else { return false }
            if let heard = res?.heardReply {
                snapshot.latestHeardText = heard
                FuguangLog.info("Agent heard(len=\(heard.count)): \"\(String(heard.prefix(24)))\"", category: .agent)
                await appendContextUserTurn("[用户语音回复] \(heard)")
                consecutiveTextTurns = 0
                return true
            }
        }
        if consecutiveTextTurns >= 2 {
            if snapshot.capturedShots.isEmpty {
                isPaused = true
                snapshot.latestSubtitle = clean.isEmpty ? "准备好随时点继续，我立刻带你拍！" : clean
                snapshot.phase = .paused
                await publishSnapshot()
            } else {
                await wrapGracefully(summary: clean.isEmpty ? "先看看刚才的成片，想补拍随时喊我！" : clean)
            }
            return false
        }
        await appendContextUserTurn("[系统提醒] 请通过工具调用（如 speak_and_direct / capture_shot / finish_shoot）继续推进，不要只发纯文字。")
        return true
    }

    private func drainPendingBargeInsIfNeeded() async {
        guard !pendingBargeIns.isEmpty else { return }
        let combined = pendingBargeIns.joined(separator: "；")
        pendingBargeIns.removeAll()
        if let obs = try? await bridge.observeScene(highRes: false), !obs.jpegData.isEmpty {
            let (part, kb) = makeAgentFastImagePart(obs.jpegData)
            FuguangLog.info("Agent barge-in attached fresh \(kb)KB frame", category: .agent)
            await appendBatchedVisualObservation(
                parts: [.text("[用户插话/指令] \(combined)\n请立刻接住用户的话并结合最新画面行动！"), part],
                summaries: ["用户指令最新画面（\(kb)KB）"]
            )
        } else {
            await appendContextUserTurn("[用户插话/指令] \(combined)\n请立刻接住用户的话，调整动作或计划！")
        }
    }

    private func appendContextUserTurn(_ body: String) async {
        let header = await buildWorkingMemoryHeader()
        messages.append(.user("\(header)\n\n\(body)"))
    }

    private func buildWorkingMemoryHeader() async -> String {
        let ctx = await bridge.currentShootingContext()
        let (telemetry, capabilities) = await bridge.currentTelemetryAndCapabilities()
        applyContext(ctx)
        return AgentPromptBuilder.formatWorkingMemoryHeader(
            actuator: ctx.actuator,
            role: ctx.role,
            policy: ctx.policy,
            isRearCamera: ctx.isRearCamera,
            telemetry: telemetry,
            capabilities: capabilities,
            plan: snapshot.shootPlan,
            capturedShots: snapshot.capturedShots,
            turnCount: snapshot.turnCount,
            turnsRemaining: max(0, config.maxTurnsPerRun - turnsInRun)
        )
    }

    internal func refreshContextIntoSnapshot() async {
        applyContext(await bridge.currentShootingContext())
    }

    private func applyContext(_ ctx: (actuator: ActuatorMode, role: ShootingRole, policy: EnvironmentPolicy, isRearCamera: Bool)) {
        snapshot.actuatorMode = ctx.actuator
        snapshot.shootingRole = ctx.role
        snapshot.environmentPolicy = ctx.policy
        snapshot.isRearCameraBlindMode = ctx.isRearCamera && ctx.role != .handheldPhotographer
    }

    internal func sealOrphanToolCalls(status: String) {
        guard let assistantIdx = messages.lastIndex(where: { $0.role == .assistant && ($0.toolCalls?.isEmpty == false) }),
              let calls = messages[assistantIdx].toolCalls else { return }
        var answered = Set<String>()
        for idx in (assistantIdx + 1)..<messages.count where messages[idx].role == .tool {
            if let id = messages[idx].toolCallID { answered.insert(id) }
        }
        let missing = calls.filter { !answered.contains($0.id) }
        guard !missing.isEmpty else { return }
        FuguangLog.info("Sealed \(missing.count) orphan tool call(s) (status: \(status))", category: .agent)
        let insertAt = min(assistantIdx + 1 + answered.count, messages.count)
        for (offset, call) in missing.enumerated() {
            messages.insert(.tool(callID: call.id, content: compactJSON(["ok": false, "status": .string(status)])), at: insertAt + offset)
        }
        for i in liveVisuals.indices where liveVisuals[i].messageIndex >= insertAt {
            liveVisuals[i] = VisualRecord(
                messageIndex: liveVisuals[i].messageIndex + missing.count,
                sequence: liveVisuals[i].sequence,
                summary: liveVisuals[i].summary
            )
        }
    }

    private func handleStepError(_ error: Error, generation gen: UInt64) async -> Bool {
        let friendly = (error as? LocalizedError)?.errorDescription ?? "网络有点不稳定，点继续就能接着拍"
        let isAuthError: Bool = {
            guard let ds = error as? DeepSeekError else { return false }
            switch ds {
            case .missingAPIKey, .unauthorized, .forbidden, .invalidBaseURL: return true
            default: return false
            }
        }()

        if !isAuthError && consecutiveErrors < config.maxTransientRetries {
            consecutiveErrors += 1
            FuguangLog.warning(
                "Agent transient step error (retry \(consecutiveErrors)/\(config.maxTransientRetries))",
                error: error,
                category: .agent
            )
            let calm = "网络卡了一下，等我两秒…"
            snapshot.latestSubtitle = calm
            await publishSnapshot()
            _ = try? await bridge.speakAndDirect(speech: calm, expectReply: false, waitForReady: false, maxWaitSeconds: 0)
            if config.errorRetryDelayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: config.errorRetryDelayNanoseconds)
            }
            return isActive(gen)
        }

        // Preserve 100% of `capturedShots` and `shootPlan` cleanly in `.paused`.
        FuguangLog.error(
            "Agent paused after step error (preserved \(snapshot.capturedShots.count) shot(s))",
            error: error,
            category: .agent
        )
        isPaused = true
        snapshot.latestSubtitle = friendly
        snapshot.lastToolSummary = friendly
        snapshot.activeCountdown = nil
        snapshot.humanMoveDirection = nil
        snapshot.humanMoveHint = nil
        snapshot.phase = .paused
        await publishSnapshot()
        return false
    }

    private func wrapGracefully(summary: String) async {
        if snapshot.topShotIDs.isEmpty {
            let passed = snapshot.passedShots.map(\.shotID)
            snapshot.topShotIDs = passed.isEmpty ? snapshot.capturedShots.map(\.shotID) : passed
        }
        snapshot.wrapSummary = summary
        snapshot.latestSubtitle = summary
        snapshot.activeCountdown = nil
        snapshot.humanMoveDirection = nil
        snapshot.humanMoveHint = nil
        snapshot.phase = .finished
        await publishSnapshot()
    }

    internal func compactJSON(_ dict: [String: AgentJSONValue]) -> String {
        AgentJSONValue.object(dict).compactJSONString()
    }

    internal func publishSnapshot() async {
        await bridge.onSnapshotUpdated(snapshot)
    }

    /// Detects exact, substring (`>= 6` chars), or character-bigram Dice (`>= 0.65`) duplicate directions (`#496`).
    internal static func isNearDuplicateSpeech(_ candidate: String, previous: String) -> Bool {
        let stripSet = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(CharacterSet(charactersIn: "，。！？、；：「」『』~～…"))
        func normalize(_ text: String) -> String {
            text.unicodeScalars.filter { !stripSet.contains($0) }.map(String.init).joined().lowercased()
        }
        let a = normalize(candidate), b = normalize(previous)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        if min(a.count, b.count) >= 6, (a.contains(b) || b.contains(a)) { return true }
        let charsA = Array(a), charsB = Array(b)
        guard charsA.count >= 2, charsB.count >= 2 else { return false }
        let bigramsA = Set((0..<(charsA.count - 1)).map { "\(charsA[$0])\(charsA[$0 + 1])" })
        let bigramsB = Set((0..<(charsB.count - 1)).map { "\(charsB[$0])\(charsB[$0 + 1])" })
        let overlap = bigramsA.intersection(bigramsB).count
        let dice = Double(2 * overlap) / Double(bigramsA.count + bigramsB.count)
        return dice >= 0.65
    }
}
