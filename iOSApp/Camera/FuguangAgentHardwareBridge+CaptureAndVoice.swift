import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import Foundation
import FuguangCore
import Vision

extension FuguangAgentHardwareBridge {

    // MARK: - V5.0 Qwen-Omni Realtime Video Frame Pump

    /// Waits briefly (up to `maxWaitMs`, default `600ms`) after `switchCamera(to:)` for the new camera's
    /// ISP to emit its first fresh preview frame so immediate AI observation never fails `.previewFrameUnavailable`.
    internal func waitForFreshCameraFrameAfterSwap(maxWaitMs: Int = 600) async {
        let stepMs = 50
        let maxSteps = max(1, maxWaitMs / stepMs)
        for _ in 0..<maxSteps {
            if cameraEngine.hasFreshPreviewFrameForCurrentCamera() || Task.isCancelled {
                return
            }
            try? await Task.sleep(nanoseconds: UInt64(stepMs) * 1_000_000)
        }
    }

    /// Captures a fresh upright viewfinder frame sized for V5.1 Qwen-Omni Realtime `input_image_buffer.append`
    /// in a single GPU pass (`maxEdge: 512`, `jpegQuality: 0.65`, typically `< 45 KB`).
    public func captureRealtimeVideoFrameJPEG() async -> Data? {
        let preset = ImageEncodingPreset(maxEdge: 512, jpegQuality: 0.65, detail: .low)
        do {
            let encoded = try await cameraEngine.captureCurrentPreviewForAI(preset: preset)
            return encoded.jpegData.count <= 150_000 ? encoded.jpegData : nil
        } catch {
            FuguangLog.warning("Realtime video frame capture failed", error: error, category: .camera)
            return nil
        }
    }

    // MARK: - AgentHardwareBridge: Speak, Listen & Dual-Trigger Wait

    public func speakAndDirect(
        speech: String,
        expectReply: Bool,
        waitForReady: Bool,
        maxWaitSeconds: Double
    ) async throws -> AgentSpeakResult {
        let generation = interruptGeneration
        let trimmed = speech.trimmingCharacters(in: .whitespacesAndNewlines)

        if !trimmed.isEmpty {
            emitTransientSnapshot { snapshot in
                snapshot.phase = .speaking
                snapshot.latestSubtitle = trimmed
            }
            if !isRealtimeAudioManagedExternally {
                let finished = await voiceDirector.speak(trimmed)
                guard finished, generation == interruptGeneration, !Task.isCancelled else {
                    return AgentSpeakResult(heardReply: nil, interrupted: true, timedOut: false)
                }
            }
        }

        // Dual-trigger wait: parallel verbal readiness ("好了/可以了/开始") + scene-change-and-settle (1.2s), capped at 10s.
        if waitForReady {
            return await runDualTriggerWaitForReady(
                maxWaitSeconds: min(max(maxWaitSeconds.isFinite ? maxWaitSeconds : 8.0, 2.0), 10.0),
                generation: generation
            )
        }

        if expectReply {
            emitTransientSnapshot { snapshot in
                snapshot.phase = .listening
            }
            let listenSeconds = min(max(maxWaitSeconds.isFinite && maxWaitSeconds > 0 ? maxWaitSeconds : 12.0, 3.0), 25.0)
            let reply = await voiceDirector.listenForReply(
                maxSeconds: listenSeconds,
                silenceEndpointSeconds: 1.4,
                playChime: true
            )
            return AgentSpeakResult(
                heardReply: reply.text,
                interrupted: reply.interrupted || generation != interruptGeneration,
                timedOut: reply.timedOut
            )
        }

        return AgentSpeakResult(heardReply: nil, interrupted: false, timedOut: false)
    }

    // MARK: - AgentHardwareBridge: Atomic Capture + Candid Anti-OOM Burst

    public func captureShot(
        planShotID: String?,
        preSpeech: String?,
        countdownFrom: Int,
        style: AgentCaptureStyle,
        saveRAW: Bool
    ) async throws -> AgentCaptureOutcome {
        let generation = interruptGeneration
        let isBlindRear = (cameraEngine.cameraPosition == .back) && (resolvedShootingRole() != .handheldPhotographer)

        emitTransientSnapshot { snapshot in
            snapshot.phase = .capturing
            if let line = preSpeech?.trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty {
                snapshot.latestSubtitle = line
            }
        }
        defer {
            emitTransientSnapshot { snapshot in
                snapshot.activeCountdown = nil
            }
        }

        // 1. Optional pre-capture cue spoken right before the countdown.
        //    When preSpeech is nil/empty AND countdownFrom == 0 (e.g. V5.0 Qwen Realtime counting natively),
        //    skip voiceDirector TTS completely and fire physical shutter in 0ms!
        let trimmedPreSpeech = preSpeech?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedPreSpeech.isEmpty && !isRealtimeAudioManagedExternally {
            let spoke = await voiceDirector.speak(trimmedPreSpeech)
            if !spoke || generation != interruptGeneration || Task.isCancelled {
                throw CancellationError()
            }
        }

        // 2. Atomic rhythmic countdown (0ms handoff straight into physical shutter after "1"!).
        let clampedCountdown = min(max(countdownFrom, 0), 5)
        let savedTorchLevel: Float = (activeStudioLightMode == .rearTorch)
            ? Float(0.15 + (0.40 * activeStudioLightIntensity))
            : 0.0
        let shouldPulseRearBeacon = isBlindRear && (activeStudioLightMode != .rearTorch)
        var activePulseTask: Task<Void, Never>?

        if clampedCountdown > 0 {
            for tick in stride(from: clampedCountdown, through: 1, by: -1) {
                guard generation == interruptGeneration, !Task.isCancelled else {
                    activePulseTask?.cancel()
                    throw CancellationError()
                }
                emitTransientSnapshot { snapshot in
                    snapshot.phase = .capturing
                    snapshot.activeCountdown = tick
                }

                // In Blind Rear 48MP mode (when continuous rear fill light isn't active), pulse the rear LED Torch visually.
                if shouldPulseRearBeacon {
                    activePulseTask?.cancel()
                    let pulseCount = (tick == 1) ? 2 : 1
                    activePulseTask = Task { @MainActor [weak self] in
                        guard let self = self else { return }
                        for i in 0..<pulseCount {
                            if Task.isCancelled { break }
                            await self.cameraEngine.flashRearTorchPulse(durationMs: 50, level: 0.35)
                            if i + 1 < pulseCount && !Task.isCancelled {
                                try? await Task.sleep(nanoseconds: 70_000_000)
                            }
                        }
                    }
                }

                if isRealtimeAudioManagedExternally {
                    try? await Task.sleep(nanoseconds: 850_000_000)
                    guard generation == interruptGeneration, !Task.isCancelled else {
                        activePulseTask?.cancel()
                        throw CancellationError()
                    }
                } else {
                    let spoke = await voiceDirector.speak("\(tick)")
                    guard spoke, generation == interruptGeneration, !Task.isCancelled else {
                        activePulseTask?.cancel()
                        throw CancellationError()
                    }

                    if tick > 1 {
                        try? await Task.sleep(nanoseconds: 180_000_000)
                    }
                }
            }

            // Guarantee any in-flight Torch pulse finishes and Torch stays OFF 150ms before exposure (zero color cast!).
            if shouldPulseRearBeacon {
                activePulseTask?.cancel()
                await activePulseTask?.value
                activePulseTask = nil
                _ = await cameraEngine.setRearTorchLevel(0.0)
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            emitTransientSnapshot { snapshot in
                snapshot.activeCountdown = nil
            }
        }

        // 3. Fire physical shutter immediately (HEIF-only for multi-frame bursts to prevent 3x75MB ProRAW OOM!).
        let previousFormat = cameraEngine.captureFormat
        let desiredFormat: CapturePhotoFormat
        if style.isMultiFrameBurst {
            desiredFormat = .heif
        } else if saveRAW {
            desiredFormat = cameraEngine.capabilities.supportsProRAW ? .proRAW : .raw
        } else {
            desiredFormat = .heif
        }

        if desiredFormat != previousFormat {
            cameraEngine.setCaptureFormat(desiredFormat)
        }
        var isShutterGateActive = true
        onCaptureShutterGateChanged?(true)
        defer {
            if desiredFormat != previousFormat {
                cameraEngine.setCaptureFormat(previousFormat)
            }
            if isShutterGateActive {
                onCaptureShutterGateChanged?(false)
            }
        }

        let winningPhoto: CapturedPhoto
        do {
            if style.isMultiFrameBurst {
                let burstFrames = try await cameraEngine.captureBurst(count: 3, intervalSeconds: 0.16)
                if let best = await Self.selectBestCandidFrame(from: burstFrames) {
                    winningPhoto = best
                } else {
                    cameraEngine.clearBurstBuffer()
                    throw CameraEngineError.previewFrameUnavailable
                }
                // Immediately drop all other burst frames from memory.
                cameraEngine.clearBurstBuffer()
            } else {
                winningPhoto = try await cameraEngine.capturePhoto()
            }
        } catch {
            if savedTorchLevel > 0.01 && isStudioActive
                && activeStudioLightMode == .rearTorch && cameraEngine.cameraPosition == .back {
                _ = await cameraEngine.setRearTorchLevel(savedTorchLevel)
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            isShutterGateActive = false
            onCaptureShutterGateChanged?(false)
            throw error
        }

        let captureFinishedAt = ProcessInfo.processInfo.systemUptime
        if savedTorchLevel > 0.01 && isStudioActive
            && activeStudioLightMode == .rearTorch && cameraEngine.cameraPosition == .back {
            _ = await cameraEngine.setRearTorchLevel(savedTorchLevel)
        }

        // 4. Cache full-resolution bytes to per-session temp storage (VETO-3: NEVER pollute Apple Photos
        //    with unvetted/rejected shots; winners are saved cleanly when user taps 保存精选到相册!).
        await cacheSessionPhotoToTemp(winningPhoto)

        // 5. Render crisp 960px graded hero preview + 960px ungraded original (for 按住看原图)
        //    + 1024px inspection JPEG for qwen3.8-max Vision Critic entirely off MainActor.
        let (inspectionJPEG, heroGradedJPEG, heroOriginalJPEG) = try await encodeInspectionAndHeroPreviews(for: winningPhoto)

        // Immediately release heavy 48MP RAW/HEIF bytes from CameraEngine after temp caching.
        cameraEngine.releaseRawDataForLastCapturedPhoto()

        // Ensure uplink shutter gate covers at least 250ms past physical shutter release.
        let elapsedSinceCapture = ProcessInfo.processInfo.systemUptime - captureFinishedAt
        if elapsedSinceCapture < 0.25 {
            try? await Task.sleep(nanoseconds: UInt64((0.25 - elapsedSinceCapture) * 1_000_000_000))
        }
        isShutterGateActive = false
        onCaptureShutterGateChanged?(false)

        let shot = CapturedAgentShot(
            shotID: winningPhoto.id.uuidString,
            planShotID: planShotID,
            phAssetLocalID: nil,
            capturedAt: winningPhoto.capturedAt,
            recipe: winningPhoto.appliedRecipe,
            verdictPassed: nil,
            verdictReason: nil,
            thumbnailData: heroGradedJPEG,
            originalUnfilteredData: heroOriginalJPEG
        )

        return AgentCaptureOutcome(shot: shot, inspectionJPEG: inspectionJPEG)
    }

    // MARK: - Private Dual-Trigger Wait For Ready

    private func runDualTriggerWaitForReady(
        maxWaitSeconds: Double,
        generation: UInt64
    ) async -> AgentSpeakResult {
        emitTransientSnapshot { snapshot in
            snapshot.phase = .waitingForUser
        }

        let baselineLuma = Double(cameraEngine.telemetry.meanLuma)
        let baselineAttitude = motionTracker.currentAttitudeSnapshot()
        let startedAt = ProcessInfo.processInfo.systemUptime

        // Acoustic guard before opening low-power verbal readiness mic.
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard generation == interruptGeneration, !Task.isCancelled else {
            return AgentSpeakResult(interrupted: true, triggerReason: "interrupted")
        }

        let recognizer = voiceDirector.speechRecognizer
        recognizer.isStudioAudioSessionManaged = voiceDirector.isStudioSessionActive
        var micActive = false
        do {
            try await recognizer.startListening()
            micActive = recognizer.isListening
        } catch {
            FuguangLog.warning("Dual-trigger wait mic start failed; falling back to visual/motion trigger", error: error, category: .voice)
        }
        defer {
            if micActive && recognizer.isListening {
                recognizer.cancelListening()
            }
            voiceDirector.restoreSpeakerRouteAfterListening()
        }

        var lastSpeech = ""
        var lastSpeechChangeAt = startedAt
        var sceneChanged = false
        var lastSceneChangeAt = startedAt
        var lastLuma = baselineLuma
        var lastAttitude = baselineAttitude

        var triggerReason = "timeout"
        var heardReply: String?
        var wasInterrupted = false

        while true {
            try? await Task.sleep(nanoseconds: 200_000_000)
            let now = ProcessInfo.processInfo.systemUptime

            if generation != interruptGeneration || Task.isCancelled {
                wasInterrupted = true
                triggerReason = "interrupted"
                break
            }

            // A. Verbal readiness check ("好了/可以了/开始" or settled user sentence) with tail-echo filtering.
            if micActive {
                let currentText = voiceDirector.sanitizeHeardTranscript(recognizer.transcript) ?? ""
                if !currentText.isEmpty {
                    if currentText != lastSpeech {
                        lastSpeech = currentText
                        lastSpeechChangeAt = now
                    }
                    if VoiceEchoFilter.containsReadinessKeyword(currentText) {
                        heardReply = currentText
                        triggerReason = "user_verbal_ready"
                        break
                    }
                    if (now - lastSpeechChangeAt) >= 1.1 {
                        heardReply = currentText
                        triggerReason = "user_verbal_ready"
                        break
                    }
                }
            }

            // B. Scene brightness / motion change followed by >= 1.2s continuous settle.
            let curLuma = Double(cameraEngine.telemetry.meanLuma)
            let curAttitude = motionTracker.currentAttitudeSnapshot()
            let lumaDeltaFromBase = abs(curLuma - baselineLuma)
            let lumaStep = abs(curLuma - lastLuma)

            var attitudeDeltaFromBase = 0.0
            var attitudeStep = 0.0
            if let base = baselineAttitude, let cur = curAttitude {
                attitudeDeltaFromBase = max(
                    abs(MotionMath.shortestAngleDeltaDegrees(from: base.yawDegrees, to: cur.yawDegrees)),
                    abs(cur.pitchDegrees - base.pitchDegrees)
                )
            }
            if let prev = lastAttitude, let cur = curAttitude {
                attitudeStep = max(
                    abs(MotionMath.shortestAngleDeltaDegrees(from: prev.yawDegrees, to: cur.yawDegrees)),
                    abs(cur.pitchDegrees - prev.pitchDegrees)
                )
            }

            if lumaDeltaFromBase >= 0.09 || attitudeDeltaFromBase >= 12.0 {
                sceneChanged = true
            }
            if lumaStep >= 0.03 || attitudeStep >= 2.5 {
                lastSceneChangeAt = now
            }
            lastLuma = curLuma
            lastAttitude = curAttitude

            if sceneChanged && (now - lastSceneChangeAt) >= 1.2 {
                triggerReason = "scene_changed_and_settled"
                break
            }

            if (now - startedAt) >= maxWaitSeconds {
                triggerReason = "timeout"
                break
            }
        }

        if micActive && recognizer.isListening {
            recognizer.cancelListening()
            micActive = false
        }

        let freshFrame = try? await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
        return AgentSpeakResult(
            heardReply: heardReply,
            interrupted: wasInterrupted,
            timedOut: (triggerReason == "timeout"),
            triggerReason: triggerReason,
            latestFrameJPEG: freshFrame?.jpegData
        )
    }

    // MARK: - Private Encoding, Candid Frame Selection & Helpers

    private func encodeInspectionAndHeroPreviews(for photo: CapturedPhoto) async throws -> (Data, Data?, Data?) {
        // Render upright graded 1024px CGImage on PhotoExportActor (safe for 48MP ProRAW).
        let needsGrading = !photo.appliedRecipe.isIdentity || photo.virtualApertureBlurRadius > 0.05
        let gradedCG: CGImage?
        if !photo.imageData.isEmpty && needsGrading {
            do {
                gradedCG = try await photoExporter.renderPreviewCGImage(
                    imageData: photo.imageData,
                    isRAW: photo.isRAW,
                    recipe: photo.appliedRecipe,
                    masks: photo.semanticMasks,
                    depthData: photo.depthDataImage,
                    virtualApertureBlurRadius: photo.virtualApertureBlurRadius,
                    maxDisplayDimension: 1024.0
                )
            } catch {
                FuguangLog.warning("Graded inspection preview render failed; using raw preview fallback", error: error, category: .grading)
                gradedCG = nil
            }
        } else {
            gradedCG = photo.previewCGImage
        }

        let rawPreviewCG = photo.previewCGImage
        let rawBytes = photo.imageData
        let targetGradedCG = gradedCG ?? rawPreviewCG

        return try await Task.detached(priority: .userInitiated) {
            try autoreleasepool {
                let inspection: EncodedImageResult
                let heroGraded: Data?

                if let cgImage = targetGradedCG {
                    inspection = try ImageEncoder.encode(cgImage: cgImage, preset: .darkroom)
                    heroGraded = (try? ImageEncoder.encode(cgImage: cgImage, maxEdge: 960, jpegQuality: 0.78))?.jpegData
                } else if !rawBytes.isEmpty {
                    inspection = try ImageEncoder.encode(imageData: rawBytes, preset: .darkroom)
                    heroGraded = (try? ImageEncoder.encode(imageData: rawBytes, maxEdge: 960, jpegQuality: 0.78))?.jpegData
                } else {
                    throw CameraEngineError.previewFrameUnavailable
                }

                let heroOriginal: Data?
                if !needsGrading {
                    heroOriginal = heroGraded
                } else if let rawCG = rawPreviewCG {
                    heroOriginal = (try? ImageEncoder.encode(cgImage: rawCG, maxEdge: 960, jpegQuality: 0.74))?.jpegData
                } else if !rawBytes.isEmpty {
                    heroOriginal = (try? ImageEncoder.encode(imageData: rawBytes, maxEdge: 960, jpegQuality: 0.74))?.jpegData
                } else {
                    heroOriginal = heroGraded
                }

                return (inspection.jpegData, heroGraded, heroOriginal)
            }
        }.value
    }

    /// Selects the sharpest, best open-eye candid frame from a rapid 3-frame HEIF burst entirely off `@MainActor`.
    private nonisolated static func selectBestCandidFrame(from frames: [CapturedPhoto]) async -> CapturedPhoto? {
        guard let first = frames.first else { return nil }
        guard frames.count > 1 else { return first }
        let scoredPairs: [(index: Int, cgImage: CGImage?, byteCount: Int)] = frames.enumerated().map {
            ($0.offset, $0.element.previewCGImage, $0.element.imageData.count)
        }

        let bestIndex: Int = await Task.detached(priority: .userInitiated) {
            var winningIdx = 0
            var winningScore = -Double.infinity

            for item in scoredPairs {
                let score = autoreleasepool { () -> Double in
                    guard let cgImage = item.cgImage else {
                        return Double(item.byteCount) * 1e-6
                    }
                    let sharpness = estimateSharpnessScore(cgImage: cgImage)
                    let eyeScore = estimateFaceEyeOpennessBonus(cgImage: cgImage)
                    return sharpness + eyeScore
                }
                if score > winningScore {
                    winningScore = score
                    winningIdx = item.index
                }
            }
            return winningIdx
        }.value

        return frames[bestIndex]
    }

    /// Lightweight on-device Vision face-landmark eye aspect ratio bonus so blinked candid frames lose automatically.
    private nonisolated static func estimateFaceEyeOpennessBonus(cgImage: CGImage) -> Double {
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil,
              let face = request.results?.first,
              let landmarks = face.landmarks else {
            return 0.0
        }

        func eyeAspectRatio(_ region: VNFaceLandmarkRegion2D?) -> Double? {
            guard let pts = region?.normalizedPoints, pts.count >= 4 else { return nil }
            var minX = Double.greatestFiniteMagnitude
            var maxX = -Double.greatestFiniteMagnitude
            var minY = Double.greatestFiniteMagnitude
            var maxY = -Double.greatestFiniteMagnitude
            for p in pts {
                minX = min(minX, Double(p.x))
                maxX = max(maxX, Double(p.x))
                minY = min(minY, Double(p.y))
                maxY = max(maxY, Double(p.y))
            }
            let width = max(maxX - minX, 1e-4)
            return (maxY - minY) / width
        }

        let ratios = [eyeAspectRatio(landmarks.leftEye), eyeAspectRatio(landmarks.rightEye)].compactMap { $0 }
        guard !ratios.isEmpty else { return 0.0 }
        let avgEAR = ratios.reduce(0.0, +) / Double(ratios.count)
        // Strongly reward open eyes (typical EAR ~0.24–0.38) over closed/blinking eyes (<0.16).
        return avgEAR * 120.0
    }

    /// Fast downsampled luminance gradient-energy sharpness metric (zero GPU allocation, <2ms on 96px thumbnail).
    private nonisolated static func estimateSharpnessScore(cgImage: CGImage) -> Double {
        let size = 96
        var pixels = [UInt8](repeating: 0, count: size * size)
        guard let ctx = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return 0.0
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var energy = 0.0
        for y in 1..<(size - 1) {
            let row = y * size
            for x in 1..<(size - 1) {
                let c = Int(pixels[row + x])
                let gx = Int(pixels[row + x + 1]) - Int(pixels[row + x - 1])
                let gy = Int(pixels[row + size + x]) - Int(pixels[row - size + x])
                let lap = (Int(pixels[row + x + 1]) + Int(pixels[row + x - 1])
                    + Int(pixels[row + size + x]) + Int(pixels[row - size + x]) - (4 * c))
                energy += Double(gx * gx + gy * gy + lap * lap)
            }
        }
        return energy / Double((size - 2) * (size - 2) * 1000)
    }
}
