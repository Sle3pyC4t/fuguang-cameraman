import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import Foundation
import FuguangCore
import Vision

extension FuguangAgentHardwareBridge {

    // MARK: - Camera Swap Warm-Up Helper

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

    // MARK: - AgentHardwareBridge: Speak, Listen & Dual-Trigger Wait

    public func speakAndDirect(
        speech: String,
        expectReply: Bool,
        waitForReady: Bool,
        maxWaitSeconds: Double
    ) async throws -> AgentSpeakResult {
        let generation = interruptGeneration
        let trimmed = speech.trimmingCharacters(in: .whitespacesAndNewlines)

        // Capture visual pose baseline BEFORE speech so poses adjusted DURING the 4–5s TTS are detected immediately!
        let preSpeechPixels: [UInt8]? = waitForReady ? await cameraEngine.capturePreviewGrayscale16x16() : nil

        if !trimmed.isEmpty {
            emitTransientSnapshot { snapshot in
                snapshot.phase = .speaking
                snapshot.latestSubtitle = trimmed
            }
            let finished = await voiceDirector.speak(trimmed)
            guard finished, generation == interruptGeneration, !Task.isCancelled else {
                return AgentSpeakResult(heardReply: nil, interrupted: true, timedOut: false)
            }
        }

        // Dual-trigger wait: parallel verbal readiness + pre-speech 16×16 pose-settle (0.9s) / steady-hold (2.2s), default 4.0s.
        if waitForReady {
            let requested = (maxWaitSeconds.isFinite && maxWaitSeconds > 0) ? maxWaitSeconds : 4.0
            return await runDualTriggerWaitForReady(
                maxWaitSeconds: min(max(requested, 2.0), 6.0),
                generation: generation,
                preSpeechBaselinePixels: preSpeechPixels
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

        // 1. Optional pre-capture cue spoken right before the countdown (skipped when nil/empty for 0ms candid shutter!).
        let trimmedPreSpeech = preSpeech?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedPreSpeech.isEmpty {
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

                let spoke = await voiceDirector.speak("\(tick)")
                guard spoke, generation == interruptGeneration, !Task.isCancelled else {
                    activePulseTask?.cancel()
                    throw CancellationError()
                }
                if tick > 1 {
                    try? await Task.sleep(nanoseconds: 180_000_000)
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
        defer {
            if desiredFormat != previousFormat {
                cameraEngine.setCaptureFormat(previousFormat)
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
            throw error
        }

        if savedTorchLevel > 0.01 && isStudioActive
            && activeStudioLightMode == .rearTorch && cameraEngine.cameraPosition == .back {
            _ = await cameraEngine.setRearTorchLevel(savedTorchLevel)
        }

        // 4. Cache full-resolution bytes to per-session temp storage (VETO-3: NEVER pollute Apple Photos
        //    with unvetted/rejected shots; winners are saved cleanly when user taps 保存精选到相册!).
        await cacheSessionPhotoToTemp(winningPhoto)

        // 5. Render crisp 960px graded hero preview + 960px ungraded original (for 按住看原图)
        //    + 448px agentFast inspection JPEG for qwen3-vl-plus entirely off MainActor.
        let (inspectionJPEG, heroGradedJPEG, heroOriginalJPEG) = try await encodeInspectionAndHeroPreviews(for: winningPhoto)

        // Immediately release heavy 48MP RAW/HEIF bytes from CameraEngine after temp caching.
        cameraEngine.releaseRawDataForLastCapturedPhoto()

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
        generation: UInt64,
        preSpeechBaselinePixels: [UInt8]? = nil
    ) async -> AgentSpeakResult {
        emitTransientSnapshot { snapshot in
            snapshot.phase = .waitingForUser
        }

        let baselineLuma = Double(cameraEngine.telemetry.meanLuma)
        let baselineAttitude = motionTracker.currentAttitudeSnapshot()
        let postSpeechPixels = await cameraEngine.capturePreviewGrayscale16x16()
        let baselinePixels = preSpeechBaselinePixels ?? postSpeechPixels

        // Drain any concurrent TTS and pause StreamingPCMPlayer's AVAudioEngine BEFORE opening mic (`P0-CAM-2`).
        await voiceDirector.prepareForMicrophoneCapture()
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

        let waitLoopStartedAt = ProcessInfo.processInfo.systemUptime
        var lastSpeech = ""
        var lastSpeechChangeAt = waitLoopStartedAt
        var sceneChanged = false
        var lastSceneChangeAt = waitLoopStartedAt
        var steadySince = waitLoopStartedAt
        var lastLuma = baselineLuma
        var lastAttitude = baselineAttitude
        var lastPixels = postSpeechPixels ?? baselinePixels
        var maxBaseDiff = 0.0
        var maxStepDiff = 0.0

        var triggerReason = "timeout"
        var heardReply: String?
        var wasInterrupted = false

        while true {
            try? await Task.sleep(nanoseconds: 250_000_000)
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

            // B. Off-main 16×16 pixel-diff vs pre-speech baseline (>0.055) + steady hold (0.9s pose_settled / 2.2s user_held_steady).
            let curPixels = await cameraEngine.capturePreviewGrayscale16x16()
            var pixelStepDiff = 0.0
            var pixelBaseDiff = 0.0
            if let cur = curPixels {
                if let prev = lastPixels {
                    pixelStepDiff = Self.meanAbsPixelDiff(prev, cur)
                    if pixelStepDiff > maxStepDiff { maxStepDiff = pixelStepDiff }
                }
                if let base = baselinePixels {
                    pixelBaseDiff = Self.meanAbsPixelDiff(base, cur)
                    if pixelBaseDiff > maxBaseDiff { maxBaseDiff = pixelBaseDiff }
                }
                lastPixels = cur
            }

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

            if pixelStepDiff > 0.045 || pixelBaseDiff > 0.055 || lumaDeltaFromBase >= 0.09 || attitudeDeltaFromBase >= 12.0 {
                sceneChanged = true
            }
            if pixelStepDiff >= 0.025 || lumaStep >= 0.025 || attitudeStep >= 2.0 {
                lastSceneChangeAt = now
                steadySince = now
            }
            lastLuma = curLuma
            lastAttitude = curAttitude

            if sceneChanged && (now - lastSceneChangeAt) >= 0.9 {
                triggerReason = "pose_settled"
                break
            }

            if (now - steadySince) >= 2.2 {
                triggerReason = "user_held_steady"
                break
            }

            if (now - waitLoopStartedAt) >= maxWaitSeconds {
                triggerReason = "timeout"
                break
            }
        }

        if micActive && recognizer.isListening {
            recognizer.cancelListening()
            micActive = false
        }

        let waitElapsedMs = max(0, Int(((ProcessInfo.processInfo.systemUptime - waitLoopStartedAt) * 1000.0).rounded()))
        FuguangLog.info(
            "wait_for_ready exit: reason=\(triggerReason), elapsed=\(waitElapsedMs)ms, sceneChanged=\(sceneChanged), maxBaseDiff=\(String(format: "%.3f", maxBaseDiff)), maxStepDiff=\(String(format: "%.3f", maxStepDiff)), heard=\"\(heardReply ?? "")\"",
            category: .voice
        )

        let freshFrame = try? await cameraEngine.captureCurrentPreviewForAI(preset: .agentFast)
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
                    inspection = try ImageEncoder.encode(cgImage: cgImage, preset: .agentFast)
                    heroGraded = (try? ImageEncoder.encode(cgImage: cgImage, maxEdge: 960, jpegQuality: 0.78))?.jpegData
                } else if !rawBytes.isEmpty {
                    inspection = try ImageEncoder.encode(imageData: rawBytes, preset: .agentFast)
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

    /// Computes normalized `[0, 1]` mean absolute luminance difference between two 16×16 grayscale frames.
    private nonisolated static func meanAbsPixelDiff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let count = min(a.count, b.count)
        guard count > 0 else { return 0.0 }
        var sum = 0
        for i in 0..<count {
            sum += abs(Int(a[i]) - Int(b[i]))
        }
        return Double(sum) / Double(count * 255)
    }
}
