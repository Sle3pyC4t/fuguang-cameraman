import Foundation

// MARK: - Server Event Loop, Parallel Tool Batching, Silent Check-In & Watchdog

extension QwenRealtimeSessionController {

    private static let nonFatalServerErrorCodes: Set<String> = [
        "response_cancel_not_active",
        "conversation_already_has_active_response",
        "input_audio_buffer_commit_empty",
        "item_truncate_invalid"
    ]

    internal func runReceiveLoop(generation gen: UInt64, transport activeTransport: any QwenRealtimeTransport) async {
        while gen == generationID && !Task.isCancelled {
            let rawText: String
            do {
                rawText = try await activeTransport.receive()
            } catch {
                guard gen == generationID else { return }
                let reason = FuguangLog.redactSecrets(error.localizedDescription)
                FuguangLog.warning("Qwen-Omni receive loop ended: \(reason)", category: .network)
                cancelSilentCheckInTimer()
                cancelPlaybackDrainFallback()
                cancelThinkingWatchdog()
                connectionActive = false
                activeResponseID = nil
                isRemoteAudioPlaying = false
                await callbacks.onConnectionStateChanged?(false)
                if snapshot.phase != .finished && snapshot.phase != .idle && !snapshot.phase.isError {
                    let friendly = "实时连接已断开，点继续即可重连。"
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

    internal func handleServerEvent(_ event: QwenRealtimeServerEvent, generation gen: UInt64) async {
        switch event {
        case .sessionCreated(let sid), .sessionUpdated(let sid):
            FuguangLog.debug("Qwen-Omni session event (\(sid ?? "active"))", category: .network)

        case .speechStarted:
            // Instant barge-in flush (<20ms) and cancel stale response audio/subtitles.
            await callbacks.onBargeInFlushAudio?()
            isRemoteAudioPlaying = false
            wakePlaybackDrainWaiters()
            consecutiveSilentCheckIns = 0
            cancelSilentCheckInTimer()
            cancelPlaybackDrainFallback()
            cancelThinkingWatchdog()
            if let oldID = activeResponseID {
                markResponseCancelled(oldID)
                activeResponseID = nil
            }
            queuedToolCallsForResponse.removeAll()
            currentTranscriptBuffer = ""
            snapshot.activeCountdown = nil
            snapshot.humanMoveDirection = nil
            snapshot.humanMoveHint = nil
            if !isPaused && !isCapturingShutter && snapshot.phase != .finished {
                snapshot.phase = .listening
                await publishSnapshot()
            }
            FuguangLog.info("Qwen-Omni VAD speech_started -> flushed playback", category: .agent)

        case .speechStopped:
            hasSentAudioSinceLastCommit = false
            FuguangLog.info("Qwen-Omni VAD speech_stopped", category: .agent)
            if !isPaused && !isCapturingShutter && snapshot.phase == .listening {
                snapshot.phase = .thinking
                await publishSnapshot()
                armThinkingWatchdog(generation: gen)
            }

        case .inputAudioBufferCommitted:
            hasSentAudioSinceLastCommit = false
            FuguangLog.debug("Qwen-Omni input_audio_buffer.committed -> reset audio-before-image gate", category: .network)

        case .inputAudioTranscriptionCompleted(_, let transcript):
            let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                consecutiveSilentCheckIns = 0
                snapshot.latestHeardText = trimmed
                await publishSnapshot()
                FuguangLog.info("Qwen-Omni heard(len=\(trimmed.count)): \"\(String(trimmed.prefix(24)))\"", category: .agent)
            }

        case .inputAudioTranscriptionFailed(_, let errorMessage):
            FuguangLog.warning("Qwen-Omni input ASR failed: \(errorMessage ?? "unknown")", category: .network)

        case .responseCreated(let responseID):
            cancelThinkingWatchdog()
            cancelSilentCheckInTimer()
            cancelPlaybackDrainFallback()
            activeResponseID = responseID ?? "resp_\(UUID().uuidString.prefix(8))"
            currentTranscriptBuffer = ""
            currentResponseFinalTranscript = ""
            currentResponseAudioChunks = 0
            currentResponseAudioBytes = 0
            queuedToolCallsForResponse.removeAll()
            responseHadAssistantSpeech = false

        case .audioDelta(let responseID, _, let pcm24kData):
            guard !isPaused else { return }
            if let responseID, cancelledResponseIDs.contains(responseID) { return }
            cancelThinkingWatchdog()
            responseHadAssistantSpeech = true
            currentResponseAudioChunks += 1
            currentResponseAudioBytes += pcm24kData.count
            totalPlaybackChunksReceived += 1
            let didSchedulePlayback = await callbacks.onAudioDelta?(pcm24kData) ?? false
            if didSchedulePlayback {
                isRemoteAudioPlaying = true
                if snapshot.phase != .speaking && !isCapturingShutter && snapshot.phase != .movingCamera {
                    snapshot.phase = .speaking
                    await publishSnapshot()
                }
            }

        case .transcriptDelta(let responseID, _, let delta):
            guard !isPaused, !delta.isEmpty else { return }
            if let responseID, cancelledResponseIDs.contains(responseID) { return }
            cancelThinkingWatchdog()
            responseHadAssistantSpeech = true
            currentTranscriptBuffer += delta
            let clean = AgentPromptBuilder.sanitizeSpokenCopy(currentTranscriptBuffer)
            if !clean.isEmpty {
                currentResponseFinalTranscript = clean
                snapshot.latestSubtitle = clean
                if snapshot.phase != .speaking && !isCapturingShutter && snapshot.phase != .movingCamera {
                    snapshot.phase = .speaking
                }
                await publishSnapshot()
            }

        case .transcriptDone(let responseID, _, let text):
            if let responseID, cancelledResponseIDs.contains(responseID) { return }
            let finalSource = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? currentTranscriptBuffer
                : text
            let clean = AgentPromptBuilder.sanitizeSpokenCopy(finalSource)
            currentTranscriptBuffer = ""
            if !clean.isEmpty {
                responseHadAssistantSpeech = true
                currentResponseFinalTranscript = clean
                snapshot.latestSubtitle = clean
                await publishSnapshot()
            }

        case .messageItemDone(let responseID, _, let text):
            if let responseID, cancelledResponseIDs.contains(responseID) { return }
            if responseID == nil && activeResponseID == nil && !cancelledResponseIDs.isEmpty { return }
            let clean = AgentPromptBuilder.sanitizeSpokenCopy(text)
            if !clean.isEmpty && currentTranscriptBuffer.isEmpty {
                responseHadAssistantSpeech = true
                currentResponseFinalTranscript = clean
                snapshot.latestSubtitle = clean
                await publishSnapshot()
            }

        case .audioDone:
            break

        case .functionCallItemAdded(let callID, let name, _):
            cancelThinkingWatchdog()
            pendingCallNames[callID] = name
            if pendingCallArguments[callID] == nil {
                pendingCallArguments[callID] = ""
            }

        case .functionCallArgumentsDelta(let callID, let delta):
            pendingCallArguments[callID, default: ""] += delta

        case .functionCallArgumentsDone(let callID, let name, let arguments):
            let resolvedName = name ?? pendingCallNames[callID]
            let resolvedArgs = arguments.isEmpty ? (pendingCallArguments[callID] ?? "{}") : arguments
            enqueueOrDispatchToolCall(callID: callID, name: resolvedName, rawArguments: resolvedArgs, generation: gen)

        case .functionCallItemDone(let callID, let name, let arguments, _):
            pendingCallNames[callID] = name
            let resolvedArgs = arguments.isEmpty ? (pendingCallArguments[callID] ?? "{}") : arguments
            enqueueOrDispatchToolCall(callID: callID, name: name, rawArguments: resolvedArgs, generation: gen)

        case .responseDone(let responseID, let status, let errorMessage):
            cancelThinkingWatchdog()
            let wasCancelled = (status == "cancelled") || (responseID.map { cancelledResponseIDs.contains($0) } ?? false)
            let queuedBatch = wasCancelled ? [] : queuedToolCallsForResponse
            queuedToolCallsForResponse.removeAll()

            let audioChunks = currentResponseAudioChunks
            let audioBytes = currentResponseAudioBytes
            let subtitlePreview = String(snapshot.latestSubtitle.prefix(32))
            FuguangLog.info(
                "Qwen-Omni response.done (id: \(responseID ?? "-"), status: \(status ?? "completed"), audio: \(audioChunks)c/\(audioBytes)B, tools: \(queuedBatch.count), text: \"\(subtitlePreview)\")",
                category: .agent
            )

            if activeResponseID == responseID || responseID == nil {
                activeResponseID = nil
            }
            if wasCancelled { return }

            if status == "failed" {
                let reason = errorMessage ?? "服务本轮生成失败"
                FuguangLog.error("Qwen-Omni response.done failed: \(reason)", category: .network)
                isRemoteAudioPlaying = false
                snapshot.latestSubtitle = "刚才网络抖了一下，直接说话或点「拍一张」继续！"
                snapshot.phase = .listening
                await publishSnapshot()
                return
            }

            if !queuedBatch.isEmpty {
                dispatchToolBatch(queuedBatch, generation: gen)
                return
            }

            // V5.2 Verbal `tools: 0` Safety Net (`VETO-2`): inspect ONLY this response's transcript!
            let spoken = currentResponseFinalTranscript
            currentResponseFinalTranscript = ""
            let fallbackKey = responseID ?? "resp_\(snapshot.turnCount)_\(spoken.prefix(12))"
            if !spoken.isEmpty && lastVerbalFallbackResponseID != fallbackKey {
                if let waitForCountdown = Self.verbalCaptureFallbackMode(for: spoken), !isCapturingShutter {
                    lastVerbalFallbackResponseID = fallbackKey
                    launchVerbalCaptureFallback(waitForCountdownDrain: waitForCountdown, generation: gen)
                    return
                }
                if Self.matchesVerbalFinishIntent(spoken) && !snapshot.capturedShots.isEmpty {
                    lastVerbalFallbackResponseID = fallbackKey
                    launchVerbalFinishFallback(summary: spoken, generation: gen)
                    return
                }
            }

            if isRemoteAudioPlaying && audioBytes > 0 {
                // Wait for `notifyPlaybackDrained()` from `RealtimeAudioEngine`, with safe fallback for silent/suppressed speaker modes.
                let estimatedSeconds = min(max(Double(audioBytes) / 48_000.0 + 1.0, 0.35), 20.0)
                armPlaybackDrainFallback(afterSeconds: estimatedSeconds, generation: gen)
            } else {
                isRemoteAudioPlaying = false
                await evaluateTransitionToListening(generation: gen)
            }

        case .error(let code, let message):
            cancelThinkingWatchdog()
            if message.localizedCaseInsensitiveContains("append image before append audio") {
                hasSentAudioSinceLastCommit = false
                FuguangLog.warning("Qwen-Omni recoverable audio-before-image warning: \(message)", category: .network)
                return
            }
            if let code, Self.nonFatalServerErrorCodes.contains(code) {
                FuguangLog.warning("Qwen-Omni non-fatal server warning (\(code)): \(message)", category: .network)
                if activeResponseID == nil && snapshot.phase == .thinking {
                    snapshot.phase = .listening
                    await publishSnapshot()
                }
                return
            }
            FuguangLog.error("Qwen-Omni server error (code: \(code ?? "unknown")): \(message)", category: .network)
            let friendly = QwenRealtimeError.serverError(code: code, message: message).errorDescription ?? message
            snapshot.phase = .error(friendly)
            snapshot.latestSubtitle = friendly
            await publishSnapshot()

        case .ignored(let eventType):
            if seenIgnoredEventTypes.insert(eventType).inserted {
                FuguangLog.debug("Qwen-Omni ignored server event type: \(eventType)", category: .network)
            }

        case .malformed(let preview):
            FuguangLog.warning("Qwen-Omni malformed server frame: \(preview)", category: .network)
        }
    }

    // MARK: - Zero-Blocking Parallel Tool Batching

    private func enqueueOrDispatchToolCall(
        callID: String,
        name: String?,
        rawArguments: String,
        generation gen: UInt64
    ) {
        guard gen == generationID else { return }
        guard !executedCallIDs.contains(callID),
              !queuedToolCallsForResponse.contains(where: { $0.callID == callID }) else { return }
        let resolvedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let item = QueuedToolCall(callID: callID, name: resolvedName, arguments: rawArguments)

        if activeResponseID != nil {
            // Inside a real `response.created ... response.done` turn: queue until `response.done` to batch cleanly!
            queuedToolCallsForResponse.append(item)
        } else {
            // Standalone tool event outside a `response.created` envelope: execute without blocking `runReceiveLoop`.
            dispatchToolBatch([item], generation: gen)
        }
    }

    private func dispatchToolBatch(_ batch: [QueuedToolCall], generation gen: UInt64) {
        let deduped = batch.filter { executedCallIDs.insert($0.callID).inserted }
        guard !deduped.isEmpty else { return }
        for item in deduped {
            pendingCallNames.removeValue(forKey: item.callID)
            pendingCallArguments.removeValue(forKey: item.callID)
        }

        hasRunningToolBatch = true
        cancelSilentCheckInTimer()
        cancelPlaybackDrainFallback()

        let previousTask = toolBatchTask
        toolBatchTask = Task { [weak self] in
            if let previousTask { await previousTask.value }
            guard let self else { return }
            await self.runToolBatch(deduped, generation: gen)
        }
    }

    private func runToolBatch(_ batch: [QueuedToolCall], generation gen: UInt64) async {
        defer { if gen == generationID { hasRunningToolBatch = false } }
        guard gen == generationID, !Task.isCancelled else { return }

        var allFollowupJPEGs: [Data] = []
        var outputsToSend: [(callID: String, toolName: String, json: String)] = []
        var finishedShoot = false

        for item in batch {
            guard gen == generationID, !isPaused, !Task.isCancelled else { return }
            if shouldAwaitPlaybackDrainBeforeTool(item) {
                let estimatedMax = min(max(Double(currentResponseAudioBytes) / 48_000.0 + 1.0, 0.4), 12.0)
                await waitForRemotePlaybackDrainIfNeeded(maxSeconds: estimatedMax, generation: gen)
                guard gen == generationID, !isPaused, !Task.isCancelled, activeResponseID == nil else { return }
            }
            FuguangLog.info("Qwen-Omni tool call: \(item.name) (\(item.callID))", category: .agent)
            let outcome = await executeRealtimeTool(name: item.name, rawArguments: item.arguments)
            outputsToSend.append((item.callID, item.name, outcome.json))
            if !outcome.followupJPEGs.isEmpty {
                allFollowupJPEGs.append(contentsOf: outcome.followupJPEGs)
            }
            if outcome.finishedShoot {
                finishedShoot = true
                break
            }
        }

        guard gen == generationID, let transport else { return }
        snapshot.turnCount += 1
        consecutiveSilentCheckIns = 0
        await publishSnapshot()

        do {
            for entry in outputsToSend {
                try await transport.send(
                    text: QwenRealtimeClientEvent.functionCallOutputCreate(callID: entry.callID, outputJSON: entry.json)
                )
            }

            if !allFollowupJPEGs.isEmpty {
                await ensureInitialAudioSentIfNeeded(transport: transport)
                for jpeg in allFollowupJPEGs.prefix(3) {
                    if let imagePayload = encodeBoundedImageEvent(jpegData: jpeg) {
                        try await transport.send(text: imagePayload)
                        totalVideoFramesSent += 1
                        lastVideoFrameBytes = jpeg.count
                    }
                }
            }

            if finishedShoot {
                generationID &+= 1
                await teardownCurrentTransport(notifyDisconnected: true)
                FuguangLog.info("Qwen-Omni closed WebSocket cleanly after finish_shoot", category: .network)
            } else if !isPaused && gen == generationID && activeResponseID == nil {
                try await transport.send(text: QwenRealtimeClientEvent.responseCreate())
                armThinkingWatchdog(generation: gen)
            }
        } catch {
            FuguangLog.warning("Qwen-Omni failed to send tool batch outputs", error: error, category: .network)
            if finishedShoot {
                generationID &+= 1
                await teardownCurrentTransport(notifyDisconnected: true)
            }
        }
    }

    // MARK: - True Listening Transition, Silent-Obedience Visual Check-In & Watchdog

    internal func evaluateTransitionToListening(generation gen: UInt64) async {
        guard gen == generationID, connectionActive, !isPaused, !isCapturingShutter else { return }
        guard activeResponseID == nil, !isRemoteAudioPlaying, !hasRunningToolBatch else { return }
        guard snapshot.phase != .finished, !snapshot.phase.isError else { return }

        if snapshot.phase == .speaking || snapshot.phase == .thinking {
            snapshot.phase = .listening
            await publishSnapshot()
        }

        if responseHadAssistantSpeech && consecutiveSilentCheckIns < Self.maxConsecutiveSilentCheckIns {
            armSilentCheckInTimer(generation: gen)
        }
    }

    internal func shouldAwaitPlaybackDrainBeforeTool(_ item: QueuedToolCall) -> Bool {
        guard isRemoteAudioPlaying, let tool = AgentToolName(tolerant: item.name) else { return false }
        switch tool {
        case .finishShoot:
            return true
        case .captureShot:
            let data = item.arguments.data(using: .utf8)
            let parsed = data.flatMap { try? JSONDecoder().decode(AgentJSONValue.self, from: $0) }
            let rawStyle = (parsed?["style"]?.stringValue ?? "").lowercased().replacingOccurrences(of: "_", with: "")
            let isStillCountdown = rawStyle == "stillcountdown"
            let countdown = parsed?["countdown_from"]?.intValue ?? 0
            // V5.2 Instant Candid: candidMotion / burstBest fire IMMEDIATELY (0ms) — ONLY explicit stillCountdown waits!
            return isStillCountdown && countdown == 0
        default:
            return false
        }
    }

    internal func waitForRemotePlaybackDrainIfNeeded(maxSeconds: Double, generation gen: UInt64) async {
        guard isRemoteAudioPlaying, !isPaused, gen == generationID else { return }
        let timeoutNanos = UInt64(max(maxSeconds, 0.1) * 1_000_000_000)
        let fallback = Task { [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNanos)
            guard !Task.isCancelled, let self else { return }
            await self.handlePlaybackDrainFallback(generation: gen)
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if !isRemoteAudioPlaying || isPaused || gen != generationID {
                cont.resume()
            } else {
                playbackDrainWaiters.append(cont)
            }
        }
        fallback.cancel()
    }

    private func armPlaybackDrainFallback(afterSeconds: Double, generation gen: UInt64) {
        playbackDrainFallbackTask?.cancel()
        let nanos = UInt64(afterSeconds * 1_000_000_000)
        playbackDrainFallbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            await self.handlePlaybackDrainFallback(generation: gen)
        }
    }

    private func handlePlaybackDrainFallback(generation gen: UInt64) async {
        guard gen == generationID else { return }
        await notifyPlaybackDrained()
    }

    internal func cancelPlaybackDrainFallback() {
        playbackDrainFallbackTask?.cancel()
        playbackDrainFallbackTask = nil
    }

    private func armSilentCheckInTimer(generation gen: UInt64) {
        silentCheckInTask?.cancel()
        let delayNanos = UInt64(silentCheckInDelaySeconds * 1_000_000_000)
        silentCheckInTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNanos)
            guard !Task.isCancelled, let self else { return }
            await self.performSilentObedienceCheckIn(generation: gen)
        }
    }

    internal func cancelSilentCheckInTimer() {
        silentCheckInTask?.cancel()
        silentCheckInTask = nil
    }

    private func performSilentObedienceCheckIn(generation gen: UInt64) async {
        guard gen == generationID, connectionActive, !isPaused, !isCapturingShutter else { return }
        guard activeResponseID == nil, !isRemoteAudioPlaying, !hasRunningToolBatch else { return }
        guard snapshot.phase == .listening, consecutiveSilentCheckIns < Self.maxConsecutiveSilentCheckIns else { return }
        guard let transport else { return }

        consecutiveSilentCheckIns += 1
        let attempt = consecutiveSilentCheckIns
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
            let nudge = "[现场自动检查] 用户已按你刚才的指令调整好并保持静止，请直接看最新这一帧：已经到位就 0 废话或最多吐 2–4 字（「好，别动！」）立刻调用 capture_shot(countdown_from: 0, style: \"candidMotion\") 抓拍；严禁播报「我要开始抓拍了」，严禁重复念叨同一个身体动作！"
            try await transport.send(text: QwenRealtimeClientEvent.conversationUserTextCreate(text: nudge))
            try await transport.send(text: QwenRealtimeClientEvent.responseCreate())
            armThinkingWatchdog(generation: gen)
            FuguangLog.info("Qwen-Omni silent-obedience visual check-in #\(attempt)/\(Self.maxConsecutiveSilentCheckIns)", category: .agent)
        } catch {
            FuguangLog.warning("Qwen-Omni silent check-in failed", error: error, category: .network)
        }
    }

    internal func armThinkingWatchdog(generation gen: UInt64) {
        thinkingWatchdogTask?.cancel()
        let nanos = UInt64(thinkingWatchdogSeconds * 1_000_000_000)
        thinkingWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            await self.handleThinkingWatchdogFired(generation: gen)
        }
    }

    internal func cancelThinkingWatchdog() {
        thinkingWatchdogTask?.cancel()
        thinkingWatchdogTask = nil
    }

    private func handleThinkingWatchdogFired(generation gen: UInt64) async {
        guard gen == generationID, connectionActive, !isPaused, !isCapturingShutter else { return }
        guard activeResponseID == nil, !hasRunningToolBatch, snapshot.phase == .thinking else { return }
        FuguangLog.warning("Qwen-Omni .thinking watchdog fired after \(String(format: "%.1fs", thinkingWatchdogSeconds)); recovering to .listening", category: .network)
        snapshot.latestSubtitle = "刚才响应有点慢，直接说话或点「拍一张」继续！"
        snapshot.phase = .listening
        await publishSnapshot()
    }
}
