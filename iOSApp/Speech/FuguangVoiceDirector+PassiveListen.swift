import Foundation
import FuguangCore

extension FuguangVoiceDirector {

    // MARK: - V6.3 Always-On Continuous Studio Microphone

    /// Enables or disables the continuous passive microphone between TTS turns (`thinking`, `capturing`,
    /// post-verdict, and idle moments while a shoot is running) so the user can speak or interrupt at ANY time.
    public func setAlwaysOnListeningEnabled(_ enabled: Bool) {
        isAlwaysOnListeningEnabled = enabled
        if enabled {
            resumeAlwaysOnListeningIfEligible()
        } else {
            pauseAlwaysOnListening(cancelMic: !isExplicitMicOwnerActive)
        }
    }

    /// Marks whether an explicit caller (`listenForReply` or `runDualTriggerWaitForReady`) currently owns
    /// `speechRecognizer`, pausing the passive loop while active and resuming it seamlessly on exit.
    public func setExplicitMicOwnerActive(_ active: Bool) {
        isExplicitMicOwnerActive = active
        if active {
            pauseAlwaysOnListening(cancelMic: true)
        } else {
            resumeAlwaysOnListeningIfEligible()
        }
    }

    internal var canRunAlwaysOnListening: Bool {
        isAlwaysOnListeningEnabled
            && isStudioSessionActive
            && state != .speaking
            && !isExplicitMicOwnerActive
            && backgroundSpeakTask == nil
    }

    internal func pauseAlwaysOnListening(cancelMic: Bool) {
        passiveListenGeneration &+= 1
        passiveListenTask?.cancel()
        passiveListenTask = nil
        if cancelMic && speechRecognizer.isListening {
            speechRecognizer.cancelListening()
        }
    }

    public func resumeAlwaysOnListeningIfEligible() {
        guard canRunAlwaysOnListening, passiveListenTask == nil else { return }
        passiveListenGeneration &+= 1
        let gen = passiveListenGeneration
        passiveListenTask = Task { @MainActor [weak self] in
            await self?.runAlwaysOnListeningLoop(generation: gen)
        }
    }

    private func runAlwaysOnListeningLoop(generation: UInt64) async {
        defer {
            if passiveListenGeneration == generation {
                passiveListenTask = nil
            }
            if !isExplicitMicOwnerActive && speechRecognizer.isListening {
                speechRecognizer.cancelListening()
            }
            if isStudioSessionActive && !isExplicitMicOwnerActive && state != .speaking {
                activatePlaybackAudioSession()
            }
        }

        while generation == passiveListenGeneration, !Task.isCancelled, canRunAlwaysOnListening {
            // 250ms speaker-reverb guard so trailing loudspeaker decay never triggers self-transcription.
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard generation == passiveListenGeneration, !Task.isCancelled, canRunAlwaysOnListening else { break }

            pcmPlayer.pauseEngine()
            activateRecordingAudioSession()
            speechRecognizer.isStudioAudioSessionManaged = isStudioSessionActive
            liveTranscript = ""

            do {
                try await speechRecognizer.startListening()
            } catch {
                FuguangLog.warning("Always-on mic start failed; retrying shortly", error: error, category: .voice)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                continue
            }

            guard generation == passiveListenGeneration, !Task.isCancelled, canRunAlwaysOnListening else {
                if !isExplicitMicOwnerActive && speechRecognizer.isListening {
                    speechRecognizer.cancelListening()
                }
                break
            }
            guard speechRecognizer.isListening else {
                try? await Task.sleep(nanoseconds: 500_000_000)
                continue
            }

            var lastSpeech = ""
            var lastChangeAt = ProcessInfo.processInfo.systemUptime

            while generation == passiveListenGeneration, !Task.isCancelled, canRunAlwaysOnListening {
                try? await Task.sleep(nanoseconds: 120_000_000)
                let now = ProcessInfo.processInfo.systemUptime

                guard generation == passiveListenGeneration, !Task.isCancelled, canRunAlwaysOnListening else {
                    if !isExplicitMicOwnerActive && speechRecognizer.isListening {
                        speechRecognizer.cancelListening()
                    }
                    break
                }

                let rawCurrent = speechRecognizer.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                let filteredCurrent = sanitizeHeardTranscript(rawCurrent) ?? ""

                if !filteredCurrent.isEmpty && filteredCurrent != lastSpeech {
                    lastSpeech = filteredCurrent
                    lastChangeAt = now
                    liveTranscript = filteredCurrent
                }

                // Apple's ~55s SFSpeechRecognizer task limit ended cleanly -> emit settled speech if any and loop.
                if !speechRecognizer.isListening {
                    if !lastSpeech.isEmpty {
                        liveTranscript = ""
                        FuguangLog.info("Always-on mic heard: \"\(lastSpeech)\"", category: .voice)
                        onPassiveUserSpeech?(lastSpeech)
                    }
                    break
                }

                if !lastSpeech.isEmpty,
                   VoiceEchoFilter.containsReadinessKeyword(lastSpeech) || (now - lastChangeAt) >= 0.85 {
                    let finalRaw = await speechRecognizer.stopListening()
                    guard generation == passiveListenGeneration, !Task.isCancelled, canRunAlwaysOnListening else { break }
                    let resolved = sanitizeHeardTranscript(finalRaw) ?? lastSpeech
                    liveTranscript = ""
                    if !resolved.isEmpty {
                        FuguangLog.info("Always-on mic heard: \"\(resolved)\"", category: .voice)
                        onPassiveUserSpeech?(resolved)
                    }
                    break
                }
            }
        }
    }
}
