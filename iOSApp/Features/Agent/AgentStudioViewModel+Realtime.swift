import Foundation
import FuguangCore
import SwiftUI
@preconcurrency import UIKit

extension AgentStudioViewModel {

    internal func configureRealtimeCallbacks() async {
        let callbacks = QwenRealtimeCallbacks(
            onAudioDelta: { [weak self] pcm24k in
                await MainActor.run { [weak self] in
                    self?.realtimeAudio.enqueuePlaybackPCM16_24kHz(pcm24k) ?? false
                }
            },
            onBargeInFlushAudio: { [weak self] in
                await MainActor.run { [weak self] in
                    self?.realtimeAudio.flushPlayback()
                }
            },
            onConnectionStateChanged: { [weak self] connected in
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isRealtimeConnected = connected
                    if !connected && self.activeSessionProvider == .qwenOmniRealtime {
                        self.stopRealtimeMediaPumps()
                        if self.snapshot.phase != .idle && self.snapshot.phase != .finished {
                            self.hasPausedSessionToResume = true
                        }
                    }
                }
            }
        )
        await realtimeController.setCallbacks(callbacks)
    }

    internal func startQwenRealtimeShoot(goal: String?, preserveSessionState: Bool) async {
        await configureRealtimeCallbacks()
        let config = settings.makeQwenRealtimeConfiguration()
        let key = settings.qwenAPIKey

        do {
            realtimeAudio.isMuted = false
            realtimeAudio.isCaptureGated = false
            realtimeAudio.suppressLoudspeakerOutput = (environmentPolicy == .publicSpace)
            try await realtimeAudio.start()
            // Handshake + Turn 1 seed BEFORE starting mic upload pump so pre-connect tap clicks never trigger false barge-in!
            try await realtimeController.startSession(
                configuration: config,
                apiKey: key,
                initialGoal: goal,
                preserveSessionState: preserveSessionState
            )
            startRealtimeAudioUploadPump()
            startRealtimeVideoPump(intervalSeconds: max(config.videoFrameIntervalSeconds, 2.0))
        } catch {
            stopRealtimeMediaPumps()
            await realtimeController.stop()
            let friendly = (error as? LocalizedError)?.errorDescription ?? "启动实时摄影师失败，请稍后重试。"
            var next = snapshot
            next.phase = .error(friendly)
            next.latestSubtitle = friendly
            snapshot = next
            FuguangLog.error("AgentStudioViewModel Qwen Realtime launch failed", error: error, category: .agent)
        }
    }

    // MARK: - Realtime Media Pumps (FIFO 16kHz Audio + Throttled 0.5 FPS Video)

    internal func startRealtimeAudioUploadPump() {
        realtimeAudioContinuation?.finish()
        realtimeAudioUploadTask?.cancel()

        let stream = AsyncStream<Data>(bufferingPolicy: .bufferingNewest(8)) { continuation in
            self.realtimeAudioContinuation = continuation
            self.realtimeAudio.onCapturedPCM16Chunk = { chunk in
                continuation.yield(chunk)
            }
        }

        let controller = self.realtimeController
        realtimeAudioUploadTask = Task.detached(priority: .userInitiated) {
            for await pcmChunk in stream {
                if Task.isCancelled { break }
                _ = await controller.sendAudioPCM16(pcmChunk)
            }
        }
    }

    internal func startRealtimeVideoPump(intervalSeconds: Double) {
        realtimeVideoPumpTask?.cancel()
        let clampedInterval = min(max(intervalSeconds, 2.0), 5.0)
        let sleepNanos = UInt64(clampedInterval * 1_000_000_000)

        realtimeVideoPumpTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: sleepNanos)
                guard !Task.isCancelled, let self else { break }
                guard self.isStudioModeActive,
                      self.activeSessionProvider == .qwenOmniRealtime,
                      self.isRealtimeConnected,
                      self.snapshot.isRunning,
                      !self.realtimeAudio.isPlayingRemoteAudio else {
                    continue
                }
                switch self.snapshot.phase {
                case .speaking, .capturing, .movingCamera, .scanning:
                    continue
                default:
                    break
                }
                if let jpeg = await self.bridge.captureRealtimeVideoFrameJPEG() {
                    _ = await self.realtimeController.sendVideoFrameJPEG(jpeg)
                }
            }
        }
    }

    internal func stopRealtimeMediaPumps() {
        realtimeAudio.onCapturedPCM16Chunk = nil
        realtimeAudio.isCaptureGated = false
        realtimeAudioContinuation?.finish()
        realtimeAudioContinuation = nil
        realtimeAudioUploadTask?.cancel()
        realtimeAudioUploadTask = nil
        realtimeVideoPumpTask?.cancel()
        realtimeVideoPumpTask = nil
        realtimeAudio.stop()
    }

    internal func triggerAgentShutterFlash() {
        shutterFlashTask?.cancel()
        if settings.enableHaptics {
            FuguangHapticsEngine.shared.playShutterMechanicalRelease()
        }
        shutterFlashOpacity = 0.65
        withAnimation(.easeOut(duration: 0.18)) {
            shutterFlashOpacity = 0.0
        }
        shutterFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }
            self?.shutterFlashOpacity = 0.0
        }
    }

    internal var activeWindowScreen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .first
    }

    internal func syncScreenSoftboxBrightness(mode: StudioLightMode, intensity: Double) {
        if mode == .screenRing && intensity > 0.05 && isStudioModeActive && isSceneActive {
            guard let screen = activeWindowScreen else { return }
            if savedScreenBrightness == nil {
                savedScreenBrightness = screen.brightness
            }
            let target = CGFloat(min(max(0.75 + 0.25 * intensity, 0.75), 1.0))
            if abs(screen.brightness - target) > 0.02 {
                screen.brightness = target
            }
        } else {
            restoreScreenBrightnessIfNeeded()
        }
    }

    internal func restoreScreenBrightnessIfNeeded() {
        guard let original = savedScreenBrightness else { return }
        savedScreenBrightness = nil
        activeWindowScreen?.brightness = original
    }

}
