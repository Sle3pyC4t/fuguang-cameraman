import AVFoundation
import Foundation
import FuguangCore

extension RealtimeAudioEngine {

    // MARK: - Off-Main 16 kHz PCM16 Resampling, Echo/Shutter Gating & Chunking

    internal nonisolated func processCapturedInputBuffer(_ inputBuffer: AVAudioPCMBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        guard inputBuffer.frameLength > 0, inputBuffer.format.sampleRate > 0 else { return }

        // Downmix multi-channel VPIO Float32 inputs cleanly to ch0 mono before resampling.
        let sourceBuffer = Self.extractMonoBufferIfMultiChannelFloat(inputBuffer)

        let (chunksToEmit, shouldPublishLevel, publishedLevel, callback, warningMsg): (
            [Data], Bool, Float, (@Sendable (Data) -> Void)?, String?
        ) = audioTapState.withLock { state in
            if state.isMuted { return ([], false, 0.0, nil, nil) }

            let publishLevel = (now - state.lastLevelPublishUptime) >= Self.levelPublishIntervalSeconds
            if publishLevel { state.lastLevelPublishUptime = now }

            guard let targetFormat = state.targetFormat else { return ([], publishLevel, 0.0, nil, nil) }

            let activeConverter: AVAudioConverter
            if let existing = state.converter, existing.inputFormat == sourceBuffer.format {
                activeConverter = existing
            } else if let rebuilt = AVAudioConverter(from: sourceBuffer.format, to: targetFormat) {
                if sourceBuffer.format.channelCount > 1 {
                    rebuilt.channelMap = [NSNumber(value: 0)]
                }
                state.converter = rebuilt
                activeConverter = rebuilt
            } else {
                state.windowConverterErrors += 1
                let warn = Self.throttledConverterWarning(
                    state: &state, now: now,
                    detail: "failed to create converter from \(Int(sourceBuffer.format.sampleRate))Hz/\(sourceBuffer.format.channelCount)ch"
                )
                return ([], publishLevel, 0.0, nil, warn)
            }

            let ratio = Self.captureSampleRate / max(sourceBuffer.format.sampleRate, 1.0)
            let cap = max(1, AVAudioFrameCount(ceil(Double(sourceBuffer.frameLength) * ratio)) + 16)
            guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: cap) else {
                return ([], publishLevel, 0.0, nil, nil)
            }

            var providedInput = false
            var convertError: NSError?
            let status = activeConverter.convert(to: outputBuffer, error: &convertError) { _, outStatus in
                if providedInput { outStatus.pointee = .noDataNow; return nil }
                providedInput = true
                outStatus.pointee = .haveData
                return sourceBuffer
            }

            if status == .error || status == .endOfStream || convertError != nil {
                activeConverter.reset()
                state.windowConverterErrors += 1
                let desc = convertError?.localizedDescription ?? "status=\(status.rawValue)"
                let warn = Self.throttledConverterWarning(
                    state: &state, now: now,
                    detail: "converter reset after \(desc) (\(Int(sourceBuffer.format.sampleRate))Hz/\(sourceBuffer.format.channelCount)ch)"
                )
                return ([], publishLevel, 0.0, nil, warn)
            }

            let outSamples = Int(outputBuffer.frameLength)
            guard outSamples > 0, let int16Data = outputBuffer.int16ChannelData?[0] else {
                return ([], publishLevel, 0.0, nil, nil)
            }

            let rawRMS = Self.computePCM16RMS(int16Data, count: outSamples)
            var effectiveRMS = rawRMS

            if state.isCaptureGated {
                for i in 0..<outSamples { int16Data[i] = 0 }
                effectiveRMS = 0.0
            } else if !state.isHeadsetRouted
                        && (state.isPlayingRemoteAudio || (now - state.lastPlaybackActivityUptime) < Self.playbackTailGuardSeconds) {
                let dBFS: Float = rawRMS > 1e-6 ? 20.0 * log10f(rawRMS) : -120.0
                if dBFS < Self.echoGateSilenceDBFS {
                    for i in 0..<outSamples { int16Data[i] = 0 }
                    effectiveRMS = 0.0
                    state.windowEchoGatedFrames += 1
                } else if dBFS < Self.echoGatePassDBFS {
                    let span = Self.echoGatePassDBFS - Self.echoGateSilenceDBFS
                    let gain = min(max((dBFS - Self.echoGateSilenceDBFS) / span, 0.0), 1.0)
                    for i in 0..<outSamples {
                        int16Data[i] = Int16(max(-32_768.0, min(32_767.0, Float(int16Data[i]) * gain)))
                    }
                    effectiveRMS = rawRMS * gain
                }
            }

            if effectiveRMS > state.windowPeakRMS { state.windowPeakRMS = effectiveRMS }
            let normalizedLevel = min(max(effectiveRMS * 5.0, 0.0), 1.0)

            let byteCount = outSamples * MemoryLayout<Int16>.size
            state.pcmAccumulator.append(
                UnsafeBufferPointer(start: UnsafeRawPointer(int16Data).assumingMemoryBound(to: UInt8.self), count: byteCount)
            )

            var readyChunks: [Data] = []
            while state.pcmAccumulator.count >= Self.captureChunkBytes {
                readyChunks.append(Data(state.pcmAccumulator.prefix(Self.captureChunkBytes)))
                state.pcmAccumulator.removeFirst(Self.captureChunkBytes)
            }
            if state.onChunk != nil {
                state.windowAudioChunksSent += readyChunks.count
            }
            return (readyChunks, publishLevel, normalizedLevel, state.onChunk, nil)
        }

        if let warningMsg = warningMsg {
            FuguangLog.warning("RealtimeAudioEngine \(warningMsg)", category: .voice)
        }
        if let callback = callback {
            for chunk in chunksToEmit { callback(chunk) }
        }
        if shouldPublishLevel {
            Task { @MainActor [weak self] in
                guard let self = self, self.isRunning, !self.isMuted else { return }
                self.micAudioLevel = publishedLevel
            }
        }
    }

    internal nonisolated static func extractMonoBufferIfMultiChannelFloat(_ inputBuffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard inputBuffer.format.channelCount > 1,
              inputBuffer.format.commonFormat == .pcmFormatFloat32,
              !inputBuffer.format.isInterleaved,
              let srcCh0 = inputBuffer.floatChannelData?[0],
              let monoFormat = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: inputBuffer.format.sampleRate,
                  channels: 1,
                  interleaved: false
              ),
              let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: inputBuffer.frameLength),
              let dstCh0 = monoBuffer.floatChannelData?[0] else {
            return inputBuffer
        }
        monoBuffer.frameLength = inputBuffer.frameLength
        dstCh0.update(from: srcCh0, count: Int(inputBuffer.frameLength))
        return monoBuffer
    }

    internal nonisolated static func computePCM16RMS(_ samples: UnsafePointer<Int16>, count: Int) -> Float {
        guard count > 0 else { return 0.0 }
        let scale: Float = 1.0 / 32_768.0
        var sumSquares: Float = 0.0
        for i in 0..<count {
            let s = Float(samples[i]) * scale
            sumSquares += s * s
        }
        return sqrtf(sumSquares / Float(count))
    }

    internal nonisolated static func throttledConverterWarning(
        state: inout AudioTapState,
        now: TimeInterval,
        detail: String
    ) -> String? {
        guard (now - state.lastConverterWarningUptime) >= Self.converterWarningThrottleSeconds else {
            return nil
        }
        state.lastConverterWarningUptime = now
        return detail
    }

    // MARK: - 10s Media Diagnostics Heartbeat

    internal func startDiagnosticsHeartbeat() {
        diagnosticsHeartbeatTask?.cancel()
        diagnosticsHeartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.diagnosticsHeartbeatNanoseconds)
                guard !Task.isCancelled, let self = self, self.isRunning else { break }
                let stats = self.audioTapState.withLock { state -> (Int, Float, Int, Int, Int, Bool) in
                    let snapshot = (
                        state.windowAudioChunksSent,
                        state.windowPeakRMS,
                        state.windowPlaybackChunks,
                        state.windowConverterErrors,
                        state.windowEchoGatedFrames,
                        state.isMuted
                    )
                    state.windowAudioChunksSent = 0
                    state.windowPeakRMS = 0.0
                    state.windowPlaybackChunks = 0
                    state.windowConverterErrors = 0
                    state.windowEchoGatedFrames = 0
                    return snapshot
                }
                let msg = "RealtimeAudioEngine 10s heartbeat: audioChunks=\(stats.0), peakRMS=\(String(format: "%.3f", stats.1)), playbackChunks=\(stats.2), gated=\(stats.4), convErr=\(stats.3)"
                if stats.0 == 0 && !stats.5 {
                    FuguangLog.warning("\(msg) (0 uplink chunks while unmuted!)", category: .voice)
                } else {
                    FuguangLog.info(msg, category: .voice)
                }
            }
        }
    }
}
