import Foundation

// MARK: - Full-Duplex Qwen-Omni Realtime Session Controller

/// Actor managing a full-duplex Alibaba Cloud Bailian `qwen3.8-omni-flash-realtime` WebSocket session:
/// 16kHz PCM16 mic upload, 1 FPS JPEG video upload (strictly audio-before-image + <=256KB Base64),
/// 24kHz PCM16 audio output, <20ms VAD barge-in flushing, live subtitle streaming, and deduped tool calling.
public actor QwenRealtimeSessionController {
    internal struct RealtimeToolOutcome: Sendable {
        var json: String
        var followupJPEGs: [Data] = []
        var finishedShoot: Bool = false
    }

    internal let bridge: any AgentHardwareBridge
    private let transportFactory: @Sendable () -> any QwenRealtimeTransport
    private var callbacks: QwenRealtimeCallbacks

    private var transport: (any QwenRealtimeTransport)?
    private var receiveTask: Task<Void, Never>?
    private var generationID: UInt64 = 0

    internal var snapshot: AgentSessionSnapshot = .idle()
    internal var lastCapturedShotID: String?
    internal var isPaused: Bool = false
    internal var isCapturingShutter: Bool = false

    private var connectionActive: Bool = false
    private var hasSentInitialAudio: Bool = false
    private var loggedWaitingForAudio: Bool = false
    private var currentTranscriptBuffer: String = ""

    private var pendingCallNames: [String: String] = [:]
    private var pendingCallArguments: [String: String] = [:]
    private var executedCallIDs: Set<String> = []

    public init(
        bridge: any AgentHardwareBridge,
        transportFactory: @escaping @Sendable () -> any QwenRealtimeTransport = { URLSessionQwenRealtimeTransport() },
        callbacks: QwenRealtimeCallbacks = QwenRealtimeCallbacks()
    ) {
        self.bridge = bridge
        self.transportFactory = transportFactory
        self.callbacks = callbacks
    }

    // MARK: - Inspection & Configuration

    public var currentSnapshot: AgentSessionSnapshot { snapshot }
    public var isConnected: Bool { connectionActive }
    public var hasSentAudio: Bool { hasSentInitialAudio }

    public func setCallbacks(_ newCallbacks: QwenRealtimeCallbacks) {
        self.callbacks = newCallbacks
    }

    // MARK: - One-Tap Connection Test (Settings)

    /// Verifies Bailian credentials, workspace domain, and live `session.created`/`session.updated` handshake.
    public static func testConnection(
        configuration: QwenRealtimeConfiguration,
        apiKey: String,
        timeoutSeconds: Double = 8.0,
        transportFactory: @escaping @Sendable () -> any QwenRealtimeTransport = { URLSessionQwenRealtimeTransport() }
    ) async throws -> String {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw QwenRealtimeError.missingAPIKey
        }
        let url = try configuration.resolveWebSocketURL()
        let clampedTimeout = min(max(timeoutSeconds, 1.0), 30.0)
        let host = url.host ?? "custom"
        let transport = transportFactory()

        FuguangLog.info("Testing Qwen-Omni realtime connection (\(host), model: \(configuration.model))", category: .network)

        do {
            let result = try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask {
                    try await transport.connect(url: url, headers: ["Authorization": "Bearer \(trimmedKey)"])

                    // Step 1: Wait for server `session.created` (fail immediately on server `error`).
                    try await Self.awaitNextHandshakeEvent(on: transport, expectUpdated: false)

                    // Step 2: Send the exact production `session.update` schema (nested audio format + VAD + 8 tools).
                    let probe = QwenRealtimeClientEvent.sessionUpdate(
                        instructions: "你是扶光实时摄影师，连接校验中。",
                        voice: configuration.voice,
                        tools: AgentPromptBuilder.realtimeToolDefinitions,
                        modalities: ["text", "audio"],
                        enableSemanticVAD: true,
                        interruptResponse: true
                    )
                    try await transport.send(text: probe)

                    // Step 3: Strictly require server `session.updated` ACK before declaring connectivity healthy.
                    try await Self.awaitNextHandshakeEvent(on: transport, expectUpdated: true)
                    return "已连通通义实时服务（\(configuration.model)）"
                }

                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(clampedTimeout * 1_000_000_000))
                    await transport.close(code: .goingAway, reason: "timeout")
                    throw QwenRealtimeError.connectionTimeout
                }

                guard let first = try await group.next() else {
                    throw QwenRealtimeError.connectionTimeout
                }
                group.cancelAll()
                return first
            }

            await transport.close(code: .normalClosure, reason: "test_complete")
            FuguangLog.info("Qwen-Omni connection test succeeded (\(host))", category: .network)
            return result
        } catch {
            await transport.close(code: .normalClosure, reason: "test_failed")
            let mapped: QwenRealtimeError
            if let qwenErr = error as? QwenRealtimeError {
                mapped = qwenErr
            } else if error is CancellationError {
                mapped = .connectionTimeout
            } else {
                mapped = .transportClosed(reason: error.localizedDescription)
            }
            FuguangLog.warning("Qwen-Omni connection test failed (\(host))", error: mapped, category: .network)
            throw mapped
        }
    }

    private static func awaitHandshakeEvent(
        on transport: any QwenRealtimeTransport,
        timeoutSeconds: Double,
        expectUpdated: Bool
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await Self.awaitNextHandshakeEvent(on: transport, expectUpdated: expectUpdated)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(timeoutSeconds, 0.5) * 1_000_000_000))
                await transport.close(code: .goingAway, reason: "timeout")
                throw QwenRealtimeError.connectionTimeout
            }
            guard let _ = try await group.next() else {
                throw QwenRealtimeError.connectionTimeout
            }
            group.cancelAll()
        }
    }

    private static func awaitNextHandshakeEvent(
        on transport: any QwenRealtimeTransport,
        expectUpdated: Bool
    ) async throws {
        while !Task.isCancelled {
            let raw = try await transport.receive()
            switch QwenRealtimeServerEvent.decode(from: raw) {
            case .sessionCreated where !expectUpdated:
                return
            case .sessionUpdated where expectUpdated:
                return
            case .error(let code, let message):
                throw QwenRealtimeError.serverError(code: code, message: message)
            default:
                continue
            }
        }
        throw CancellationError()
    }

    // MARK: - Session Lifecycle

    public func startSession(
        configuration: QwenRealtimeConfiguration,
        apiKey: String,
        initialGoal: String? = nil
    ) async throws {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw QwenRealtimeError.missingAPIKey
        }
        let url = try configuration.resolveWebSocketURL()

        await teardownCurrentTransport(notifyDisconnected: false)
        generationID &+= 1
        let gen = generationID

        let ctx = await bridge.currentShootingContext()
        let (telemetry, capabilities) = await bridge.currentTelemetryAndCapabilities()
        let trimmedGoal = initialGoal?.trimmingCharacters(in: .whitespacesAndNewlines)

        hasSentInitialAudio = false
        loggedWaitingForAudio = false
        isPaused = false
        isCapturingShutter = false
        currentTranscriptBuffer = ""
        pendingCallNames.removeAll()
        pendingCallArguments.removeAll()
        executedCallIDs.removeAll()
        lastCapturedShotID = nil

        snapshot = AgentSessionSnapshot(
            phase: .thinking,
            actuatorMode: ctx.actuator,
            shootingRole: ctx.role,
            environmentPolicy: ctx.policy,
            isRearCameraBlindMode: ctx.isRearCamera && ctx.role != .handheldPhotographer,
            latestSubtitle: "正在连接通义实时摄影师…",
            latestHeardText: (trimmedGoal?.isEmpty == false) ? trimmedGoal : nil
        )
        await publishSnapshot()

        let activeTransport = transportFactory()
        self.transport = activeTransport

        do {
            try await activeTransport.connect(url: url, headers: ["Authorization": "Bearer \(trimmedKey)"])

            // Strict Bailian handshake: wait for `session.created`, send `session.update`, wait for `session.updated`.
            try await Self.awaitHandshakeEvent(on: activeTransport, timeoutSeconds: 6.0, expectUpdated: false)

            let instructions = AgentPromptBuilder.formatRealtimeSessionInstructions(
                initialGoal: trimmedGoal,
                actuator: ctx.actuator,
                role: ctx.role,
                policy: ctx.policy,
                isRearCamera: ctx.isRearCamera,
                telemetry: telemetry,
                capabilities: capabilities
            )
            let sessionPayload = QwenRealtimeClientEvent.sessionUpdate(
                instructions: instructions,
                voice: configuration.voice,
                tools: AgentPromptBuilder.realtimeToolDefinitions,
                modalities: ["text", "audio"],
                enableSemanticVAD: true,
                interruptResponse: true
            )
            try await activeTransport.send(text: sessionPayload)
            try await Self.awaitHandshakeEvent(on: activeTransport, timeoutSeconds: 6.0, expectUpdated: true)

            // Seed Turn 1 with a real live camera frame (strictly audio-before-image) so Qwen never opens blind.
            if let initialObservation = try? await bridge.observeScene(highRes: false),
               !initialObservation.jpegData.isEmpty,
               let initialImagePayload = encodeBoundedImageEvent(jpegData: initialObservation.jpegData) {
                await ensureInitialAudioSentIfNeeded(transport: activeTransport)
                try await activeTransport.send(text: initialImagePayload)
                FuguangLog.debug("Qwen-Omni seeded Turn 1 with initial live camera frame", category: .network)
            }

            // Always provide a user conversation item before `response.create` so Bailian never rejects empty input.
            let openingUserText: String
            if let trimmedGoal, !trimmedGoal.isEmpty {
                openingUserText = trimmedGoal
            } else {
                openingUserText = "我已经准备好了，请你先看看眼前画面，直接开口指挥我拍吧！"
            }
            try await activeTransport.send(text: QwenRealtimeClientEvent.conversationUserTextCreate(text: openingUserText))
            try await activeTransport.send(text: QwenRealtimeClientEvent.responseCreate())
        } catch {
            await teardownCurrentTransport(notifyDisconnected: false)
            let friendly = (error as? LocalizedError)?.errorDescription ?? "连接通义实时服务失败，请稍后重试。"
            snapshot.phase = .error(friendly)
            snapshot.latestSubtitle = friendly
            await publishSnapshot()
            FuguangLog.error("Qwen-Omni startSession failed", error: error, category: .network)
            throw error
        }

        connectionActive = true
        await callbacks.onConnectionStateChanged?(true)
        FuguangLog.info(
            "Qwen-Omni realtime session connected (host: \(url.host ?? "custom"), role: \(ctx.role.rawValue), policy: \(ctx.policy.rawValue))",
            category: .agent
        )

        receiveTask = Task { [weak self] in
            guard let self else { return }
            await self.runReceiveLoop(generation: gen, transport: activeTransport)
        }
    }

    /// Uploads a 16kHz mono PCM16 microphone chunk (`input_audio_buffer.append`).
    @discardableResult
    public func sendAudioPCM16(_ pcm16Data: Data) async -> Bool {
        guard connectionActive, !isPaused, !pcm16Data.isEmpty, let transport else { return false }
        let payload = QwenRealtimeClientEvent.inputAudioAppend(pcm16Data: pcm16Data)
        do {
            try await transport.send(text: payload)
            if !hasSentInitialAudio {
                hasSentInitialAudio = true
                FuguangLog.debug("Qwen-Omni initial audio chunk sent; video frames unlocked", category: .network)
            }
            return true
        } catch {
            FuguangLog.warning("Qwen-Omni audio upload failed", error: error, category: .network)
            return false
        }
    }

    /// Uploads a live camera JPEG frame (`input_image_buffer.append`).
    /// Strictly enforces Bailian's audio-before-image rule and `<= 256_000` Base64-byte ceiling.
    @discardableResult
    public func sendVideoFrameJPEG(_ jpegData: Data) async -> Bool {
        guard connectionActive, !isPaused, !jpegData.isEmpty, let transport else { return false }
        guard hasSentInitialAudio else {
            if !loggedWaitingForAudio {
                loggedWaitingForAudio = true
                FuguangLog.debug("Skipping video frame until first audio chunk is sent", category: .network)
            }
            return false
        }

        guard let payload = encodeBoundedImageEvent(jpegData: jpegData) else {
            return false
        }
        do {
            try await transport.send(text: payload)
            return true
        } catch {
            FuguangLog.warning("Qwen-Omni video frame upload failed", error: error, category: .network)
            return false
        }
    }

    /// Sends a quick user text utterance into the active realtime conversation (cancelling any in-flight speech).
    public func sendQuickText(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard connectionActive, !trimmed.isEmpty, let transport else { return }

        isPaused = false
        snapshot.latestHeardText = trimmed
        snapshot.activeCountdown = nil
        snapshot.humanMoveDirection = nil
        snapshot.humanMoveHint = nil
        snapshot.phase = .thinking
        await callbacks.onBargeInFlushAudio?()
        await publishSnapshot()

        do {
            try await transport.send(text: QwenRealtimeClientEvent.responseCancel())
            try await transport.send(text: QwenRealtimeClientEvent.conversationUserTextCreate(text: trimmed))
            try await transport.send(text: QwenRealtimeClientEvent.responseCreate())
        } catch {
            FuguangLog.warning("Qwen-Omni sendQuickText failed", error: error, category: .network)
        }
    }

    public func pause() async {
        guard connectionActive else { return }
        isPaused = true
        await callbacks.onBargeInFlushAudio?()
        if let transport {
            try? await transport.send(text: QwenRealtimeClientEvent.responseCancel())
        }
        snapshot.phase = .paused
        snapshot.activeCountdown = nil
        snapshot.humanMoveDirection = nil
        snapshot.humanMoveHint = nil
        await publishSnapshot()
        FuguangLog.info("Qwen-Omni realtime session paused", category: .agent)
    }

    public func resume() async {
        guard connectionActive else { return }
        isPaused = false
        await refreshContextIntoSnapshot()
        snapshot.phase = .listening
        await publishSnapshot()
        if let transport {
            try? await transport.send(text: QwenRealtimeClientEvent.conversationUserTextCreate(
                text: "[会话恢复] 用户点击继续拍摄，请衔接刚才进度继续带拍。"
            ))
            try? await transport.send(text: QwenRealtimeClientEvent.responseCreate())
        }
        FuguangLog.info("Qwen-Omni realtime session resumed", category: .agent)
    }

    public func stop() async {
        isPaused = false
        generationID &+= 1
        await callbacks.onBargeInFlushAudio?()
        await teardownCurrentTransport(notifyDisconnected: true)
        _ = try? await bridge.controlStudioLight(mode: .off, warmth: snapshot.studioLightWarmth, intensity: 0.0)
        await refreshContextIntoSnapshot()
        snapshot.studioLightMode = .off
        snapshot.studioLightIntensity = 0.0
        snapshot.phase = .idle
        snapshot.activeCountdown = nil
        snapshot.humanMoveDirection = nil
        snapshot.humanMoveHint = nil
        await publishSnapshot()
        FuguangLog.info("Qwen-Omni realtime session stopped", category: .agent)
    }

    // MARK: - Receive Loop & Event Dispatch

    private func runReceiveLoop(generation gen: UInt64, transport activeTransport: any QwenRealtimeTransport) async {
        while gen == generationID && !Task.isCancelled {
            let rawText: String
            do {
                rawText = try await activeTransport.receive()
            } catch {
                guard gen == generationID else { return }
                let reason = FuguangLog.redactSecrets(error.localizedDescription)
                FuguangLog.warning("Qwen-Omni receive loop ended: \(reason)", category: .network)
                connectionActive = false
                await callbacks.onConnectionStateChanged?(false)
                if snapshot.phase != .finished && snapshot.phase != .idle && !snapshot.phase.isError {
                    let friendly = "实时语音连接已断开，点继续即可重连。"
                    snapshot.phase = .paused
                    snapshot.latestSubtitle = friendly
                    await publishSnapshot()
                }
                return
            }

            guard gen == generationID else { return }
            await handleServerEvent(QwenRealtimeServerEvent.decode(from: rawText), generation: gen)
        }
    }

    private func handleServerEvent(_ event: QwenRealtimeServerEvent, generation gen: UInt64) async {
        switch event {
        case .sessionCreated(let sid), .sessionUpdated(let sid):
            FuguangLog.debug("Qwen-Omni session ready (\(sid ?? "active"))", category: .network)
            if snapshot.phase == .thinking {
                snapshot.phase = .listening
                await publishSnapshot()
            }

        case .speechStarted:
            // Instant barge-in flush (<20ms) before any snapshot churn.
            await callbacks.onBargeInFlushAudio?()
            currentTranscriptBuffer = ""
            snapshot.activeCountdown = nil
            snapshot.humanMoveDirection = nil
            snapshot.humanMoveHint = nil
            if !isPaused && !isCapturingShutter && snapshot.phase != .finished {
                snapshot.phase = .listening
                await publishSnapshot()
            }
            FuguangLog.debug("Qwen-Omni VAD speech_started -> flushed playback", category: .agent)

        case .speechStopped:
            if !isPaused && !isCapturingShutter && snapshot.phase == .listening {
                snapshot.phase = .thinking
                await publishSnapshot()
            }

        case .inputAudioTranscriptionCompleted(_, let transcript):
            let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                snapshot.latestHeardText = trimmed
                await publishSnapshot()
            }

        case .responseCreated:
            currentTranscriptBuffer = ""

        case .audioDelta(_, _, let pcm24kData):
            guard !isPaused else { return }
            await callbacks.onAudioDelta?(pcm24kData)
            if snapshot.phase != .speaking && !isCapturingShutter && snapshot.phase != .movingCamera {
                snapshot.phase = .speaking
                await publishSnapshot()
            }

        case .transcriptDelta(_, _, let delta):
            guard !isPaused, !delta.isEmpty else { return }
            currentTranscriptBuffer += delta
            let clean = AgentPromptBuilder.sanitizeSpokenCopy(currentTranscriptBuffer)
            if !clean.isEmpty {
                snapshot.latestSubtitle = clean
                if snapshot.phase != .speaking && !isCapturingShutter && snapshot.phase != .movingCamera {
                    snapshot.phase = .speaking
                }
                await publishSnapshot()
            }

        case .transcriptDone(_, _, let text):
            let finalSource = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? currentTranscriptBuffer
                : text
            let clean = AgentPromptBuilder.sanitizeSpokenCopy(finalSource)
            currentTranscriptBuffer = ""
            if !clean.isEmpty {
                snapshot.latestSubtitle = clean
                await publishSnapshot()
            }

        case .audioDone:
            break

        case .responseDone:
            if !isPaused && !isCapturingShutter && (snapshot.phase == .speaking || snapshot.phase == .thinking) {
                snapshot.phase = .listening
                await publishSnapshot()
            }

        case .functionCallItemAdded(let callID, let name, _):
            pendingCallNames[callID] = name
            if pendingCallArguments[callID] == nil {
                pendingCallArguments[callID] = ""
            }

        case .functionCallArgumentsDelta(let callID, let delta):
            pendingCallArguments[callID, default: ""] += delta

        case .functionCallArgumentsDone(let callID, let name, let arguments):
            let resolvedName = name ?? pendingCallNames[callID]
            let resolvedArgs = arguments.isEmpty ? (pendingCallArguments[callID] ?? "{}") : arguments
            await handleCompletedToolCall(callID: callID, name: resolvedName, rawArguments: resolvedArgs, generation: gen)

        case .functionCallItemDone(let callID, let name, let arguments, _):
            pendingCallNames[callID] = name
            let resolvedArgs = arguments.isEmpty ? (pendingCallArguments[callID] ?? "{}") : arguments
            await handleCompletedToolCall(callID: callID, name: name, rawArguments: resolvedArgs, generation: gen)

        case .error(let code, let message):
            FuguangLog.error("Qwen-Omni server error (code: \(code ?? "unknown")): \(message)", category: .network)
            // Benign cancellation race when user interrupts right as response finishes.
            if code == "response_cancel_not_active" { return }
            let friendly = QwenRealtimeError.serverError(code: code, message: message).errorDescription ?? message
            snapshot.phase = .error(friendly)
            snapshot.latestSubtitle = friendly
            await publishSnapshot()

        case .ignored, .malformed:
            break
        }
    }

    // MARK: - Deduped Tool Dispatch & Follow-Up Frame Push

    private func handleCompletedToolCall(
        callID: String,
        name: String?,
        rawArguments: String,
        generation gen: UInt64
    ) async {
        guard gen == generationID else { return }
        guard executedCallIDs.insert(callID).inserted else { return }
        defer {
            pendingCallNames.removeValue(forKey: callID)
            pendingCallArguments.removeValue(forKey: callID)
        }

        let toolName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        FuguangLog.debug("Qwen-Omni tool call: \(toolName) (\(callID))", category: .agent)

        let outcome = await executeRealtimeTool(name: toolName, rawArguments: rawArguments)
        guard gen == generationID, let transport else { return }

        snapshot.turnCount += 1
        await publishSnapshot()

        do {
            try await transport.send(
                text: QwenRealtimeClientEvent.functionCallOutputCreate(callID: callID, outputJSON: outcome.json)
            )

            // Push freshly captured/moved inspection photos via `input_image_buffer.append` before asking model to respond.
            if !outcome.followupJPEGs.isEmpty {
                await ensureInitialAudioSentIfNeeded(transport: transport)
                for jpeg in outcome.followupJPEGs.prefix(3) {
                    if let imagePayload = encodeBoundedImageEvent(jpegData: jpeg) {
                        try await transport.send(text: imagePayload)
                    }
                }
            }

            if outcome.finishedShoot {
                generationID &+= 1
                await teardownCurrentTransport(notifyDisconnected: true)
                FuguangLog.info("Qwen-Omni closed WebSocket cleanly after finish_shoot", category: .network)
            } else if !isPaused {
                try await transport.send(text: QwenRealtimeClientEvent.responseCreate())
            }
        } catch {
            FuguangLog.warning("Qwen-Omni failed to send tool output (\(toolName))", error: error, category: .network)
            if outcome.finishedShoot {
                generationID &+= 1
                await teardownCurrentTransport(notifyDisconnected: true)
            }
        }
    }

    /// Ensures Bailian's audio-before-image rule is honored even if a tool captures a photo before the first mic chunk.
    private func ensureInitialAudioSentIfNeeded(transport activeTransport: any QwenRealtimeTransport) async {
        guard !hasSentInitialAudio else { return }
        let silent10msPCM16 = Data(repeating: 0, count: 320)
        if (try? await activeTransport.send(text: QwenRealtimeClientEvent.inputAudioAppend(pcm16Data: silent10msPCM16))) != nil {
            hasSentInitialAudio = true
        }
    }

    /// Encodes `input_image_buffer.append` strictly within the 256KB Base64 ceiling, downscaling if needed.
    private func encodeBoundedImageEvent(jpegData: Data) -> String? {
        if let direct = try? QwenRealtimeClientEvent.inputImageAppend(jpegData: jpegData) {
            return direct
        }
        if let reencoded = try? ImageEncoder.encode(imageData: jpegData, preset: .viewfinder),
           let bounded = try? QwenRealtimeClientEvent.inputImageAppend(jpegData: reencoded.jpegData) {
            return bounded
        }
        FuguangLog.warning(
            "Dropped oversized realtime image frame (raw: \(jpegData.count)B exceeds 256KB Base64 limit)",
            category: .network
        )
        return nil
    }

    private func teardownCurrentTransport(notifyDisconnected: Bool) async {
        let task = receiveTask
        receiveTask = nil
        task?.cancel()

        let oldTransport = transport
        transport = nil
        let wasConnected = connectionActive
        connectionActive = false
        hasSentInitialAudio = false

        if let oldTransport {
            await oldTransport.close(code: .normalClosure, reason: "session_closed")
        }
        if notifyDisconnected && wasConnected {
            await callbacks.onConnectionStateChanged?(false)
        }
    }

    internal func refreshContextIntoSnapshot() async {
        let ctx = await bridge.currentShootingContext()
        snapshot.actuatorMode = ctx.actuator
        snapshot.shootingRole = ctx.role
        snapshot.environmentPolicy = ctx.policy
        snapshot.isRearCameraBlindMode = ctx.isRearCamera && ctx.role != .handheldPhotographer
    }

    internal func publishSnapshot() async {
        await bridge.onSnapshotUpdated(snapshot)
    }

    internal func compactJSON(_ dict: [String: AgentJSONValue]) -> String {
        AgentJSONValue.object(dict).compactJSONString()
    }
}
