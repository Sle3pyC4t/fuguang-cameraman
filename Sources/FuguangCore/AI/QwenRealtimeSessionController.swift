import Foundation
import os

// MARK: - Full-Duplex Qwen-Omni Realtime Session Controller

/// Actor managing a full-duplex Alibaba Cloud Bailian `qwen3.8-omni-flash-realtime` WebSocket session:
/// 16kHz PCM16 mic upload, throttled JPEG video frames (strictly audio-before-image + <=256KB Base64),
/// 24kHz PCM16 audio output, <20ms VAD barge-in with stale-response filtering, silent-obedience visual
/// check-ins, non-blocking parallel tool batching, and rich low-noise diagnostics.
public actor QwenRealtimeSessionController {
    internal struct RealtimeToolOutcome: Sendable {
        var json: String
        var followupJPEGs: [Data] = []
        var finishedShoot: Bool = false
    }

    internal struct QueuedToolCall: Sendable {
        let callID: String
        let name: String
        let arguments: String
    }

    internal static let maxConsecutiveSilentCheckIns = 2

    internal let bridge: any AgentHardwareBridge
    private let transportFactory: @Sendable () -> any QwenRealtimeTransport
    internal var callbacks: QwenRealtimeCallbacks
    internal let silentCheckInDelaySeconds: Double
    internal let thinkingWatchdogSeconds: Double

    internal var transport: (any QwenRealtimeTransport)?
    private var receiveTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    internal var toolBatchTask: Task<Void, Never>?
    internal var silentCheckInTask: Task<Void, Never>?
    internal var playbackDrainFallbackTask: Task<Void, Never>?
    internal var thinkingWatchdogTask: Task<Void, Never>?
    internal var playbackDrainWaiters: [CheckedContinuation<Void, Never>] = []
    internal var generationID: UInt64 = 0

    internal var snapshot: AgentSessionSnapshot = .idle()
    internal var lastCapturedShotID: String?
    internal var isPaused: Bool = false
    internal var isCapturingShutter: Bool = false

    internal var connectionActive: Bool = false
    internal var hasSentInitialAudio: Bool = false
    private var loggedWaitingForAudio: Bool = false

    internal var activeResponseID: String?
    internal var cancelledResponseIDs: [String] = []
    internal var isRemoteAudioPlaying: Bool = false
    internal var hasRunningToolBatch: Bool = false
    internal var responseHadAssistantSpeech: Bool = false
    internal var consecutiveSilentCheckIns: Int = 0
    internal var currentTranscriptBuffer: String = ""
    internal var currentResponseAudioChunks: Int = 0
    internal var currentResponseAudioBytes: Int = 0

    internal var pendingCallNames: [String: String] = [:]
    internal var pendingCallArguments: [String: String] = [:]
    internal var queuedToolCallsForResponse: [QueuedToolCall] = []
    internal var executedCallIDs: Set<String> = []
    internal var seenIgnoredEventTypes: Set<String> = []

    internal var totalAudioChunksSent: Int = 0
    internal var totalVideoFramesSent: Int = 0
    internal var lastVideoFrameBytes: Int = 0
    internal var totalPlaybackChunksReceived: Int = 0

    public init(
        bridge: any AgentHardwareBridge,
        transportFactory: @escaping @Sendable () -> any QwenRealtimeTransport = { URLSessionQwenRealtimeTransport() },
        callbacks: QwenRealtimeCallbacks = QwenRealtimeCallbacks(),
        silentCheckInDelaySeconds: Double = 3.5,
        thinkingWatchdogSeconds: Double = 10.0
    ) {
        self.bridge = bridge
        self.transportFactory = transportFactory
        self.callbacks = callbacks
        self.silentCheckInDelaySeconds = max(0.05, silentCheckInDelaySeconds)
        self.thinkingWatchdogSeconds = max(0.1, thinkingWatchdogSeconds)
    }

    // MARK: - Inspection & Configuration

    public var currentSnapshot: AgentSessionSnapshot { snapshot }
    public var isConnected: Bool { connectionActive }
    public var hasSentAudio: Bool { hasSentInitialAudio }

    public func setCallbacks(_ newCallbacks: QwenRealtimeCallbacks) {
        self.callbacks = newCallbacks
    }

    // MARK: - One-Tap Connection Test (Settings)

    /// Verifies Bailian credentials, workspace domain, and full `session.created -> session.update -> session.updated` handshake.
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

        let didTimeout = OSAllocatedUnfairLock(initialState: false)
        do {
            let result = try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask {
                    try await transport.connect(url: url, headers: ["Authorization": "Bearer \(trimmedKey)"])
                    try await Self.awaitNextHandshakeEvent(on: transport, expectUpdated: false)
                    let probe = QwenRealtimeClientEvent.sessionUpdate(
                        instructions: "你是扶光实时摄影师，连接校验中。",
                        voice: configuration.voice,
                        tools: AgentPromptBuilder.realtimeToolDefinitions,
                        modalities: ["text", "audio"],
                        enableSemanticVAD: false,
                        interruptResponse: true
                    )
                    try await transport.send(text: probe)
                    try await Self.awaitNextHandshakeEvent(on: transport, expectUpdated: true)
                    return "已连通通义实时服务（\(configuration.model)）"
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(clampedTimeout * 1_000_000_000))
                    didTimeout.withLock { $0 = true }
                    await transport.close(code: .goingAway, reason: "timeout")
                    throw QwenRealtimeError.connectionTimeout
                }
                guard let first = try await group.next() else { throw QwenRealtimeError.connectionTimeout }
                group.cancelAll()
                return first
            }

            await transport.close(code: .normalClosure, reason: "test_complete")
            FuguangLog.info("Qwen-Omni connection test succeeded (\(host))", category: .network)
            return result
        } catch {
            await transport.close(code: .normalClosure, reason: "test_failed")
            let mapped: QwenRealtimeError
            if didTimeout.withLock({ $0 }) || error is CancellationError { mapped = .connectionTimeout }
            else if let qwenErr = error as? QwenRealtimeError { mapped = qwenErr }
            else { mapped = .transportClosed(reason: error.localizedDescription) }
            FuguangLog.warning("Qwen-Omni connection test failed (\(host))", error: mapped, category: .network)
            throw mapped
        }
    }

    private static func awaitHandshakeEvent(
        on transport: any QwenRealtimeTransport,
        timeoutSeconds: Double,
        expectUpdated: Bool
    ) async throws {
        let didTimeout = OSAllocatedUnfairLock(initialState: false)
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await Self.awaitNextHandshakeEvent(on: transport, expectUpdated: expectUpdated) }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(max(timeoutSeconds, 0.5) * 1_000_000_000))
                    didTimeout.withLock { $0 = true }
                    await transport.close(code: .goingAway, reason: "timeout")
                    throw QwenRealtimeError.connectionTimeout
                }
                guard let _ = try await group.next() else { throw QwenRealtimeError.connectionTimeout }
                group.cancelAll()
            }
        } catch {
            if didTimeout.withLock({ $0 }) { throw QwenRealtimeError.connectionTimeout }
            throw error
        }
    }

    private static func awaitNextHandshakeEvent(
        on transport: any QwenRealtimeTransport,
        expectUpdated: Bool
    ) async throws {
        while !Task.isCancelled {
            let raw = try await transport.receive()
            switch QwenRealtimeServerEvent.decode(from: raw) {
            case .sessionCreated where !expectUpdated: return
            case .sessionUpdated where expectUpdated: return
            case .error(let code, let message): throw QwenRealtimeError.serverError(code: code, message: message)
            default: continue
            }
        }
        throw CancellationError()
    }

    // MARK: - Session Lifecycle

    public func startSession(
        configuration: QwenRealtimeConfiguration,
        apiKey: String,
        initialGoal: String? = nil,
        preserveSessionState: Bool = false
    ) async throws {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw QwenRealtimeError.missingAPIKey
        }
        let url = try configuration.resolveWebSocketURL()

        let preservedShots = preserveSessionState ? snapshot.capturedShots : []
        let preservedPlan = preserveSessionState ? snapshot.shootPlan : nil
        let preservedTopIDs = preserveSessionState ? snapshot.topShotIDs : []
        let preservedLastShotID = preserveSessionState ? lastCapturedShotID : nil

        await teardownCurrentTransport(notifyDisconnected: false)
        generationID &+= 1
        let gen = generationID

        let ctx = await bridge.currentShootingContext()
        let (telemetry, capabilities) = await bridge.currentTelemetryAndCapabilities()
        let trimmedGoal = initialGoal?.trimmingCharacters(in: .whitespacesAndNewlines)

        resetTransientTurnState()
        lastCapturedShotID = preservedLastShotID

        snapshot = AgentSessionSnapshot(
            phase: .thinking,
            actuatorMode: ctx.actuator,
            shootingRole: ctx.role,
            environmentPolicy: ctx.policy,
            isRearCameraBlindMode: ctx.isRearCamera && ctx.role != .handheldPhotographer,
            shootPlan: preservedPlan,
            latestSubtitle: preserveSessionState ? "正在重新连接摄影师…" : "正在连接摄影师…",
            latestHeardText: (trimmedGoal?.isEmpty == false) ? trimmedGoal : nil,
            capturedShots: preservedShots,
            topShotIDs: preservedTopIDs
        )
        await publishSnapshot()

        let activeTransport = transportFactory()
        self.transport = activeTransport

        do {
            try await activeTransport.connect(url: url, headers: ["Authorization": "Bearer \(trimmedKey)"])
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
                enableSemanticVAD: false,
                interruptResponse: true
            )
            try await activeTransport.send(text: sessionPayload)
            try await Self.awaitHandshakeEvent(on: activeTransport, timeoutSeconds: 6.0, expectUpdated: true)

            if let initialObservation = try? await bridge.observeScene(highRes: false),
               !initialObservation.jpegData.isEmpty,
               let initialImagePayload = encodeBoundedImageEvent(jpegData: initialObservation.jpegData) {
                await ensureInitialAudioSentIfNeeded(transport: activeTransport)
                try await activeTransport.send(text: initialImagePayload)
                totalVideoFramesSent += 1
                lastVideoFrameBytes = initialObservation.jpegData.count
                FuguangLog.debug("Qwen-Omni seeded Turn 1 with initial live camera frame", category: .network)
            }

            let openingUserText = buildOpeningUserText(
                trimmedGoal: trimmedGoal,
                preserveSessionState: preserveSessionState,
                shotCount: preservedShots.count,
                planProgress: preservedPlan?.progressText
            )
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
            "Qwen-Omni realtime session connected (host: \(url.host ?? "custom"), role: \(ctx.role.rawValue), policy: \(ctx.policy.rawValue), preservedShots: \(preservedShots.count))",
            category: .agent
        )

        armThinkingWatchdog(generation: gen)
        startHeartbeatMonitor(generation: gen)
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
            totalAudioChunksSent += 1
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
        guard let payload = encodeBoundedImageEvent(jpegData: jpegData) else { return false }
        do {
            try await transport.send(text: payload)
            totalVideoFramesSent += 1
            lastVideoFrameBytes = jpegData.count
            return true
        } catch {
            FuguangLog.warning("Qwen-Omni video frame upload failed", error: error, category: .network)
            return false
        }
    }

    /// Sends a quick user text utterance paired with a freshly captured live frame so the model sees current state.
    public func sendQuickText(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard connectionActive, !trimmed.isEmpty else { return }

        if let runningBatch = toolBatchTask {
            await bridge.interruptSpeechAndWait()
            await runningBatch.value
        }
        guard connectionActive, !isPaused, let transport else { return }

        isPaused = false
        consecutiveSilentCheckIns = 0
        cancelSilentCheckInTimer()
        cancelPlaybackDrainFallback()
        await cancelActiveResponseInternal(flushAudio: true)

        snapshot.latestHeardText = trimmed
        snapshot.activeCountdown = nil
        snapshot.humanMoveDirection = nil
        snapshot.humanMoveHint = nil
        snapshot.phase = .thinking
        await publishSnapshot()

        do {
            if let fresh = try? await bridge.observeScene(highRes: false),
               !fresh.jpegData.isEmpty,
               let imagePayload = encodeBoundedImageEvent(jpegData: fresh.jpegData) {
                await ensureInitialAudioSentIfNeeded(transport: transport)
                try await transport.send(text: imagePayload)
                totalVideoFramesSent += 1
                lastVideoFrameBytes = fresh.jpegData.count
            }
            try await transport.send(text: QwenRealtimeClientEvent.conversationUserTextCreate(text: trimmed))
            try await transport.send(text: QwenRealtimeClientEvent.responseCreate())
            armThinkingWatchdog(generation: generationID)
            FuguangLog.info("Qwen-Omni sendQuickText sent with fresh frame: \"\(String(trimmed.prefix(24)))\"", category: .agent)
        } catch {
            FuguangLog.warning("Qwen-Omni sendQuickText failed", error: error, category: .network)
        }
    }

    /// Cancels any active model response immediately (sending `response.cancel` ONLY when a response is active).
    public func cancelActiveResponse() async {
        consecutiveSilentCheckIns = 0
        cancelSilentCheckInTimer()
        cancelPlaybackDrainFallback()
        await cancelActiveResponseInternal(flushAudio: true)
        if connectionActive && !isPaused && !isCapturingShutter && snapshot.phase == .speaking {
            snapshot.phase = .listening
            await publishSnapshot()
        }
    }

    /// Called by `AgentStudioViewModel` when `RealtimeAudioEngine` finishes playing all scheduled 24kHz buffers.
    public func notifyPlaybackDrained() async {
        isRemoteAudioPlaying = false
        cancelPlaybackDrainFallback()
        wakePlaybackDrainWaiters()
        await evaluateTransitionToListening(generation: generationID)
    }

    internal func wakePlaybackDrainWaiters() {
        let waiters = playbackDrainWaiters
        playbackDrainWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    /// Refreshes lens/hardware context after the user flips front/rear camera mid-session and informs Qwen with a fresh frame.
    public func notifyCameraContextChanged() async {
        await refreshContextIntoSnapshot()
        await publishSnapshot()
        guard connectionActive, !isPaused, let transport else { return }

        let ctx = await bridge.currentShootingContext()
        let (_, capabilities) = await bridge.currentTelemetryAndCapabilities()
        let stops = capabilities.availableZoomFactors.map { z in
            abs(z - z.rounded()) < 0.05 ? "\(Int(z.rounded()))x" : String(format: "%.1fx", z)
        }.joined(separator: "/")
        let lensDesc = ctx.isRearCamera ? "后置主摄" : "前置镜头"

        do {
            if let fresh = try? await bridge.observeScene(highRes: false),
               !fresh.jpegData.isEmpty,
               let imagePayload = encodeBoundedImageEvent(jpegData: fresh.jpegData) {
                await ensureInitialAudioSentIfNeeded(transport: transport)
                try await transport.send(text: imagePayload)
                totalVideoFramesSent += 1
                lastVideoFrameBytes = fresh.jpegData.count
            }
            let note = "[硬件状态更新] 用户已切换为\(lensDesc)（可用变焦：\(stops)），请直接按新镜头画面继续带拍。"
            try await transport.send(text: QwenRealtimeClientEvent.conversationUserTextCreate(text: note))
            if activeResponseID == nil && !hasRunningToolBatch {
                try await transport.send(text: QwenRealtimeClientEvent.responseCreate())
                armThinkingWatchdog(generation: generationID)
            }
            FuguangLog.info("Qwen-Omni notified camera context change (\(lensDesc), stops: \(stops))", category: .agent)
        } catch {
            FuguangLog.warning("Qwen-Omni notifyCameraContextChanged failed", error: error, category: .network)
        }
    }

    public func pause() async {
        guard connectionActive else { return }
        isPaused = true
        cancelSilentCheckInTimer()
        cancelPlaybackDrainFallback()
        cancelThinkingWatchdog()
        wakePlaybackDrainWaiters()
        await bridge.interruptSpeechAndWait()
        toolBatchTask?.cancel()
        toolBatchTask = nil
        hasRunningToolBatch = false
        await cancelActiveResponseInternal(flushAudio: true)
        snapshot.phase = .paused
        snapshot.activeCountdown = nil
        snapshot.humanMoveDirection = nil
        snapshot.humanMoveHint = nil
        await publishSnapshot()
        FuguangLog.info("Qwen-Omni realtime session paused", category: .agent)
    }

    /// Resumes an active paused WebSocket session, returning `false` (after teardown) if the socket is dead
    /// so the caller can immediately reconnect with `startSession(..., preserveSessionState: true)`.
    @discardableResult
    public func resume() async -> Bool {
        guard connectionActive, let transport else { return false }
        isPaused = false
        consecutiveSilentCheckIns = 0
        await refreshContextIntoSnapshot()
        snapshot.phase = .thinking
        await publishSnapshot()

        do {
            if let fresh = try? await bridge.observeScene(highRes: false),
               !fresh.jpegData.isEmpty,
               let imagePayload = encodeBoundedImageEvent(jpegData: fresh.jpegData) {
                await ensureInitialAudioSentIfNeeded(transport: transport)
                try await transport.send(text: imagePayload)
                totalVideoFramesSent += 1
                lastVideoFrameBytes = fresh.jpegData.count
            }
            try await transport.send(text: QwenRealtimeClientEvent.conversationUserTextCreate(
                text: "[会话恢复] 用户点击继续拍摄，请看最新画面衔接刚才进度继续带拍。"
            ))
            try await transport.send(text: QwenRealtimeClientEvent.responseCreate())
            armThinkingWatchdog(generation: generationID)
            FuguangLog.info("Qwen-Omni realtime session resumed", category: .agent)
            return true
        } catch {
            FuguangLog.warning("Qwen-Omni resume failed on dead socket; tearing down for reconnect", error: error, category: .network)
            await teardownCurrentTransport(notifyDisconnected: true)
            snapshot.phase = .paused
            snapshot.latestSubtitle = "连接已断开，正在准备重连…"
            await publishSnapshot()
            return false
        }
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

    // MARK: - Internal Helpers

    private func resetTransientTurnState() {
        hasSentInitialAudio = false
        loggedWaitingForAudio = false
        isPaused = false
        isCapturingShutter = false
        activeResponseID = nil
        cancelledResponseIDs.removeAll()
        isRemoteAudioPlaying = false
        hasRunningToolBatch = false
        responseHadAssistantSpeech = false
        consecutiveSilentCheckIns = 0
        currentTranscriptBuffer = ""
        currentResponseAudioChunks = 0
        currentResponseAudioBytes = 0
        pendingCallNames.removeAll()
        pendingCallArguments.removeAll()
        queuedToolCallsForResponse.removeAll()
        executedCallIDs.removeAll()
        seenIgnoredEventTypes.removeAll()
        totalAudioChunksSent = 0
        totalVideoFramesSent = 0
        lastVideoFrameBytes = 0
        totalPlaybackChunksReceived = 0
    }

    private func buildOpeningUserText(
        trimmedGoal: String?,
        preserveSessionState: Bool,
        shotCount: Int,
        planProgress: String?
    ) -> String {
        if preserveSessionState && shotCount > 0 {
            let progressNote = planProgress.map { "，计划进度 \($0)" } ?? ""
            if let trimmedGoal, !trimmedGoal.isEmpty {
                return "[会话续接] 刚才已拍 \(shotCount) 张\(progressNote)。用户新需求：「\(trimmedGoal)」，请看最新画面继续带拍！"
            }
            return "[会话续接] 刚才已拍 \(shotCount) 张\(progressNote)，请看最新画面无缝衔接继续带拍更出彩的一张！"
        }
        if let trimmedGoal, !trimmedGoal.isEmpty {
            return trimmedGoal
        }
        return "我已经准备好了，请你先看看眼前画面，直接开口指挥我拍吧！"
    }

    private func startHeartbeatMonitor(generation gen: UInt64) {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.checkInitialAudioUploadHealth(generation: gen)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled else { return }
                let keepGoing = await self.emitMediaHeartbeatIfActive(generation: gen)
                if !keepGoing { return }
            }
        }
    }

    private func checkInitialAudioUploadHealth(generation gen: UInt64) {
        guard gen == generationID, connectionActive, !isPaused else { return }
        if totalAudioChunksSent == 0 {
            FuguangLog.warning("Qwen-Omni 3s elapsed with 0 mic audio chunks uploaded (check mic permission/engine)", category: .network)
        }
    }

    private func emitMediaHeartbeatIfActive(generation gen: UInt64) -> Bool {
        guard gen == generationID, connectionActive else { return false }
        let lastKB = String(format: "%.1f", Double(lastVideoFrameBytes) / 1024.0)
        FuguangLog.info(
            "Qwen-Omni heartbeat: audioSent=\(totalAudioChunksSent), videoSent=\(totalVideoFramesSent) (last \(lastKB)KB), playbackChunks=\(totalPlaybackChunksReceived), phase=\(snapshot.phase.displayLabel)",
            category: .network
        )
        return true
    }

    internal func cancelActiveResponseInternal(flushAudio: Bool) async {
        if flushAudio {
            await callbacks.onBargeInFlushAudio?()
        }
        isRemoteAudioPlaying = false
        currentTranscriptBuffer = ""
        queuedToolCallsForResponse.removeAll()
        if let activeID = activeResponseID {
            markResponseCancelled(activeID)
            activeResponseID = nil
            if let transport, connectionActive {
                try? await transport.send(text: QwenRealtimeClientEvent.responseCancel())
            }
        }
    }

    internal func markResponseCancelled(_ responseID: String) {
        guard !responseID.isEmpty, !cancelledResponseIDs.contains(responseID) else { return }
        cancelledResponseIDs.append(responseID)
        if cancelledResponseIDs.count > 32 {
            cancelledResponseIDs.removeFirst(cancelledResponseIDs.count - 32)
        }
    }

    internal func ensureInitialAudioSentIfNeeded(transport activeTransport: any QwenRealtimeTransport) async {
        guard !hasSentInitialAudio else { return }
        let silent10msPCM16 = Data(repeating: 0, count: 320)
        if (try? await activeTransport.send(text: QwenRealtimeClientEvent.inputAudioAppend(pcm16Data: silent10msPCM16))) != nil {
            hasSentInitialAudio = true
        }
    }

    internal func encodeBoundedImageEvent(jpegData: Data) -> String? {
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

    internal func teardownCurrentTransport(notifyDisconnected: Bool) async {
        cancelSilentCheckInTimer(); cancelPlaybackDrainFallback(); cancelThinkingWatchdog()
        wakePlaybackDrainWaiters()
        heartbeatTask?.cancel(); heartbeatTask = nil
        toolBatchTask?.cancel(); toolBatchTask = nil
        receiveTask?.cancel(); receiveTask = nil

        let oldTransport = transport
        transport = nil
        let wasConnected = connectionActive
        connectionActive = false
        hasSentInitialAudio = false
        activeResponseID = nil
        isRemoteAudioPlaying = false
        hasRunningToolBatch = false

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
