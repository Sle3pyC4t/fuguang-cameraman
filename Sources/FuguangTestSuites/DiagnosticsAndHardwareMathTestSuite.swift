import Foundation
import FuguangCore

public enum DiagnosticsAndHardwareMathTestSuite {
    public static func runAll(_ runner: inout TestRunner) async {
        // MARK: - FuguangLog Diagnostics & Redaction

        runner.run("DiagnosticsTests.fuguangLogRedactsAPIKeysAndBearerTokens") {
            FuguangLog.clearBuffer()
            defer { FuguangLog.clearBuffer() }

            let redactedSK = FuguangLog.redactSecrets("key=sk-1234567890abcdef_XYZ ok")
            try assertEqual(redactedSK, "key=sk-***REDACTED*** ok")
            try assertFalse(redactedSK.contains("1234567890abcdef"))

            let redactedBearer = FuguangLog.redactSecrets("Authorization: Bearer eyJhbGciOi.token_987654")
            try assertEqual(redactedBearer, "Authorization: Bearer ***REDACTED***")
            try assertFalse(redactedBearer.contains("eyJhbGciOi"))

            let mixed = FuguangLog.redactSecrets("bearer sk-abcdef12345678 and sk-zyxwvu87654321")
            try assertFalse(mixed.contains("abcdef12345678"))
            try assertFalse(mixed.contains("zyxwvu87654321"))
            try assertTrue(mixed.contains("Bearer ***REDACTED***"))
            try assertTrue(mixed.contains("sk-***REDACTED***"))

            try assertEqual(FuguangLog.redactSecrets(""), "")
            try assertEqual(FuguangLog.redactSecrets("short sk-123 safe text"), "short sk-123 safe text")

            struct LeakyError: LocalizedError {
                var errorDescription: String? { "Auth rejected for Bearer sk-supersecret999999" }
            }
            FuguangLog.warning("Using key sk-live_secret_token_42", category: .network)
            FuguangLog.error("Request failed", error: LeakyError(), category: .network)

            let entries = FuguangLog.recentEntries()
            try assertEqual(entries.count, 2)
            for entry in entries {
                try assertFalse(entry.contains("live_secret_token_42"))
                try assertFalse(entry.contains("supersecret999999"))
            }
            try assertTrue(entries[0].contains("sk-***REDACTED***"))
            try assertTrue(entries[1].contains("Bearer ***REDACTED***"))

            let exported = FuguangLog.exportDiagnosticsText(appVersion: "4.0.3")
            try assertFalse(exported.contains("live_secret_token_42"))
            try assertFalse(exported.contains("supersecret999999"))
            try assertTrue(exported.contains("Fuguang Diagnostics (v4.0.3)"))

            let prefixedExport = FuguangLog.exportDiagnosticsText(appVersion: "v4.0.18")
            try assertTrue(prefixedExport.contains("Fuguang Diagnostics (v4.0.18)"))
            try assertFalse(prefixedExport.contains("vv4.0.18"))
        }

        runner.run("DiagnosticsTests.fuguangLogRingBufferCapsAt500EntriesAndFormatsExport") {
            FuguangLog.clearBuffer()
            defer { FuguangLog.clearBuffer() }

            let emptyExport = FuguangLog.exportDiagnosticsText()
            try assertTrue(emptyExport.contains("Entries: 0/500"))
            try assertTrue(emptyExport.contains("(no log entries)"))

            for idx in 1...555 {
                FuguangLog.info("event-\(idx)", category: .agent)
            }

            let all = FuguangLog.recentEntries()
            try assertEqual(all.count, FuguangLog.maxBufferedEntries)
            try assertEqual(all.count, 500)
            try assertTrue(all.first?.contains("event-56") == true)
            try assertTrue(all.last?.contains("event-555") == true)
            try assertTrue(all.last?.contains("[INFO] [agent]") == true)

            let lastFive = FuguangLog.recentEntries(limit: 5)
            try assertEqual(lastFive.count, 5)
            try assertTrue(lastFive.first?.contains("event-551") == true)
            try assertTrue(lastFive.last?.contains("event-555") == true)
            try assertTrue(FuguangLog.recentEntries(limit: 0).isEmpty)

            let exportText = FuguangLog.exportDiagnosticsText(appVersion: "4.0.3")
            try assertTrue(exportText.contains("=== Fuguang Diagnostics (v4.0.3) ==="))
            try assertTrue(exportText.contains("Entries: 500/500"))
            try assertTrue(exportText.contains("event-56"))
            try assertTrue(exportText.contains("event-555"))
            try assertFalse(exportText.contains("event-55\n"))

            FuguangLog.clearBuffer()
            try assertTrue(FuguangLog.recentEntries().isEmpty)
        }

        await runner.runAsync("DiagnosticsTests.fuguangLogConcurrentLoggingIsThreadSafe") {
            FuguangLog.clearBuffer()
            defer { FuguangLog.clearBuffer() }

            let categories = FuguangLogCategory.allCases
            await withTaskGroup(of: Void.self) { group in
                for worker in 0..<12 {
                    group.addTask {
                        for step in 0..<50 {
                            let category = categories[(worker + step) % categories.count]
                            FuguangLog.info(
                                "worker-\(worker)-step-\(step) token=sk-concurrent_secret_\(worker)_\(step)",
                                category: category
                            )
                        }
                    }
                }
            }

            let entries = FuguangLog.recentEntries()
            try assertEqual(entries.count, FuguangLog.maxBufferedEntries)
            try assertEqual(entries.count, 500)
            for entry in entries {
                try assertFalse(entry.contains("concurrent_secret"))
                try assertTrue(entry.contains("sk-***REDACTED***"))
            }
        }

        await runner.runAsync("DiagnosticsTests.deepSeekAndAgentRuntimeEmitSanitizedLogsWithoutLeakingSecrets") {
            FuguangLog.clearBuffer()
            defer { FuguangLog.clearBuffer() }

            let secretKey = "sk-e2e_secret_api_key_987654321"
            let (client, host, _) = AITestHelpers.makeMockClient(apiKey: secretKey) { request, _ in
                try AITestHelpers.makeChatCompletionResponse(content: #"{"ok": true}"#, url: request.url!)
            }
            defer { AIMockHandlerRegistry.shared.unregister(host: host) }

            let connected = try await client.testConnection()
            try assertTrue(connected)

            let entries = FuguangLog.recentEntries()
            try assertTrue(entries.contains { $0.contains("[network]") && $0.contains("HTTP 200 OK") })
            for entry in entries {
                try assertFalse(entry.contains(secretKey))
                try assertFalse(entry.contains("data:image/jpeg;base64"))
            }
        }

        // MARK: - DockKitAxisMapper Pure Physics & Limits

        runner.run("DockKitMathTests.rearAndFrontCameraPitchSignInversionAndYawSign") {
            let degToRad = Double.pi / 180.0

            // Rear camera: +yaw (right) -> -y DockKit rad; +pitch (up) -> -x DockKit rad.
            let rear = DockKitAxisMapper.agentDeltaToDockKitRadians(
                yawDeltaDeg: 30.0,
                pitchDeltaDeg: 15.0,
                isFrontCamera: false
            )
            try assertEqual(rear.clampedYawDeg, 30.0, accuracy: 1e-6)
            try assertEqual(rear.clampedPitchDeg, 15.0, accuracy: 1e-6)
            try assertEqual(rear.yawRad, -30.0 * degToRad, accuracy: 1e-6)
            try assertEqual(rear.pitchRad, -15.0 * degToRad, accuracy: 1e-6)
            try assertEqual(rear.rollRad, 0.0, accuracy: 1e-9)

            // Front selfie camera: +yaw still -> -y DockKit rad; +pitch INVERTS to +x DockKit rad.
            let front = DockKitAxisMapper.agentDeltaToDockKitRadians(
                yawDeltaDeg: 30.0,
                pitchDeltaDeg: 15.0,
                isFrontCamera: true
            )
            try assertEqual(front.clampedYawDeg, 30.0, accuracy: 1e-6)
            try assertEqual(front.clampedPitchDeg, 15.0, accuracy: 1e-6)
            try assertEqual(front.yawRad, -30.0 * degToRad, accuracy: 1e-6)
            try assertEqual(front.pitchRad, 15.0 * degToRad, accuracy: 1e-6)
            try assertEqual(front.rollRad, 0.0, accuracy: 1e-9)

            // Negative agent yaw (left) -> positive DockKit yawRad; negative pitch (down) flips too.
            let rearDownLeft = DockKitAxisMapper.agentDeltaToDockKitRadians(
                yawDeltaDeg: -20.0,
                pitchDeltaDeg: -10.0,
                isFrontCamera: false
            )
            try assertEqual(rearDownLeft.yawRad, 20.0 * degToRad, accuracy: 1e-6)
            try assertEqual(rearDownLeft.pitchRad, 10.0 * degToRad, accuracy: 1e-6)
        }

        runner.run("DockKitMathTests.asymmetricMechanicalLimitsClampYawAndPitch") {
            let degToRad = Double.pi / 180.0
            let limits = DockKitAxisLimits(
                minYawDeg: -40.0,
                maxYawDeg: 80.0,
                minPitchDeg: -20.0,
                maxPitchDeg: 30.0
            )

            // Starting at yaw +60°, pitch +20°: requesting +50° yaw / +25° pitch clamps to +20° / +10°.
            let upper = DockKitAxisMapper.agentDeltaToDockKitRadians(
                yawDeltaDeg: 50.0,
                pitchDeltaDeg: 25.0,
                isFrontCamera: false,
                currentYawRad: 60.0 * degToRad,
                currentPitchRad: 20.0 * degToRad,
                limits: limits
            )
            try assertEqual(upper.clampedYawDeg, 20.0, accuracy: 1e-6)
            try assertEqual(upper.clampedPitchDeg, 10.0, accuracy: 1e-6)
            try assertEqual(upper.yawRad, -20.0 * degToRad, accuracy: 1e-6)
            try assertEqual(upper.pitchRad, -10.0 * degToRad, accuracy: 1e-6)

            // Requesting -150° yaw / -60° pitch from (+60°, +20°) clamps to (-100°, -40°).
            let lower = DockKitAxisMapper.agentDeltaToDockKitRadians(
                yawDeltaDeg: -150.0,
                pitchDeltaDeg: -60.0,
                isFrontCamera: true,
                currentYawRad: 60.0 * degToRad,
                currentPitchRad: 20.0 * degToRad,
                limits: limits
            )
            try assertEqual(lower.clampedYawDeg, -100.0, accuracy: 1e-6)
            try assertEqual(lower.clampedPitchDeg, -40.0, accuracy: 1e-6)
            try assertEqual(lower.yawRad, 100.0 * degToRad, accuracy: 1e-6)
            try assertEqual(lower.pitchRad, -40.0 * degToRad, accuracy: 1e-6)
        }

        runner.run("DockKitMathTests.flow2Pro360YawAndNonFiniteSafetyClamping") {
            let degToRad = Double.pi / 180.0

            // Continuous 360° Flow 2 Pro clamps single yaw delta to ±180° and pitch against ±35°.
            let big = DockKitAxisMapper.agentDeltaToDockKitRadians(
                yawDeltaDeg: 260.0,
                pitchDeltaDeg: 20.0,
                isFrontCamera: false,
                currentYawRad: 120.0 * degToRad,
                currentPitchRad: 25.0 * degToRad,
                limits: .flow2ProDefault
            )
            try assertEqual(big.clampedYawDeg, 180.0, accuracy: 1e-6)
            try assertEqual(big.clampedPitchDeg, 10.0, accuracy: 1e-6)

            // Non-finite inputs never produce NaN/Inf radians.
            let nonFinite = DockKitAxisMapper.agentDeltaToDockKitRadians(
                yawDeltaDeg: .nan,
                pitchDeltaDeg: .infinity,
                isFrontCamera: false,
                currentYawRad: .nan,
                currentPitchRad: -.infinity
            )
            try assertEqual(nonFinite.clampedYawDeg, 0.0, accuracy: 1e-9)
            try assertEqual(nonFinite.clampedPitchDeg, 0.0, accuracy: 1e-9)
            try assertEqual(nonFinite.yawRad, 0.0, accuracy: 1e-9)
            try assertEqual(nonFinite.pitchRad, 0.0, accuracy: 1e-9)
        }

        runner.run("DockKitMathTests.safeSweepTargetYawDegreesAndDirectionNotes") {
            let fullSweep = DockKitAxisMapper.safeSweepTargetYawDegrees(
                currentYawDeg: 0.0,
                limits: .flow2ProDefault
            )
            try assertEqual(fullSweep.count, 3)
            try assertEqual(fullSweep[0], -55.0, accuracy: 1e-6)
            try assertEqual(fullSweep[1], 0.0, accuracy: 1e-6)
            try assertEqual(fullSweep[2], 55.0, accuracy: 1e-6)

            // Tight asymmetric mechanical stops must keep all 3 sweep angles strictly inside limits.
            let tightLimits = DockKitAxisLimits(
                minYawDeg: -30.0,
                maxYawDeg: 40.0,
                minPitchDeg: -25.0,
                maxPitchDeg: 25.0
            )
            let tightSweep = DockKitAxisMapper.safeSweepTargetYawDegrees(
                currentYawDeg: 0.0,
                limits: tightLimits
            )
            try assertEqual(tightSweep.count, 3)
            try assertEqual(tightSweep[0], -25.5, accuracy: 1e-6)
            try assertEqual(tightSweep[1], 0.0, accuracy: 1e-6)
            try assertEqual(tightSweep[2], 34.0, accuracy: 1e-6)
            for angle in tightSweep {
                try assertTrue(angle >= tightLimits.minYawDeg && angle <= tightLimits.maxYawDeg)
            }

            try assertEqual(DockKitAxisMapper.scanDirectionNote(for: 0.0), "正前方 0°")
            try assertEqual(DockKitAxisMapper.scanDirectionNote(for: -45.0), "左侧 45°")
            try assertEqual(DockKitAxisMapper.scanDirectionNote(for: 32.0), "右侧 32°")
        }

        // MARK: - VoiceEchoFilter Sanitization & Readiness Keywords

        runner.run("VoiceEchoFilterTests.rejectsTrailing12CharTTSEchoAndPreservesGenuineSpeech") {
            let ttsPrompt = "站到窗边一点，准备好了就告诉我"

            // Exact & partial trailing tail echoes (<= 12 chars) must be rejected.
            try assertNil(VoiceEchoFilter.sanitizeHeardTranscript("好了", lastSpokenText: ttsPrompt))
            try assertNil(VoiceEchoFilter.sanitizeHeardTranscript("  好了！ ", lastSpokenText: ttsPrompt))
            try assertNil(VoiceEchoFilter.sanitizeHeardTranscript("告诉我", lastSpokenText: ttsPrompt))
            try assertNil(VoiceEchoFilter.sanitizeHeardTranscript("准备好了就告诉我", lastSpokenText: ttsPrompt))

            // Genuine user utterances must be preserved intact (trimmed).
            try assertEqual(
                VoiceEchoFilter.sanitizeHeardTranscript("  好了，开始拍吧  ", lastSpokenText: ttsPrompt),
                "好了，开始拍吧"
            )
            try assertEqual(
                VoiceEchoFilter.sanitizeHeardTranscript("往左边挪一点", lastSpokenText: ttsPrompt),
                "往左边挪一点"
            )

            // Words from BEFORE the trailing 12-char tail are NOT treated as tail echo.
            let longTTS = "请先把桌上的水杯移开一点点，然后往右边退半步准备好了就告诉我"
            try assertEqual(
                VoiceEchoFilter.sanitizeHeardTranscript("水杯", lastSpokenText: longTTS),
                "水杯"
            )

            // Nil lastSpokenText preserves short phrases; empty/punctuation-only returns nil.
            try assertEqual(VoiceEchoFilter.sanitizeHeardTranscript("好了", lastSpokenText: nil), "好了")
            try assertNil(VoiceEchoFilter.sanitizeHeardTranscript("   ", lastSpokenText: ttsPrompt))
            try assertNil(VoiceEchoFilter.sanitizeHeardTranscript("，。！？", lastSpokenText: nil))
        }

        runner.run("VoiceEchoFilterTests.detectsChineseAndWholeWordEnglishReadinessKeywords") {
            // Chinese readiness keywords
            try assertTrue(VoiceEchoFilter.containsReadinessKeyword("好了"))
            try assertTrue(VoiceEchoFilter.containsReadinessKeyword("可以了，拍吧"))
            try assertTrue(VoiceEchoFilter.containsReadinessKeyword("开始！"))
            try assertTrue(VoiceEchoFilter.containsReadinessKeyword("行了"))
            try assertTrue(VoiceEchoFilter.containsReadinessKeyword("我已经就位了"))

            // English whole-word readiness keywords
            try assertTrue(VoiceEchoFilter.containsReadinessKeyword("ready"))
            try assertTrue(VoiceEchoFilter.containsReadinessKeyword("OK, shoot!"))
            try assertTrue(VoiceEchoFilter.containsReadinessKeyword("okay let's go"))
            try assertTrue(VoiceEchoFilter.containsReadinessKeyword("Done."))

            // Must NOT false-positive on substrings like "look"/"book" or unrelated Chinese text
            try assertFalse(VoiceEchoFilter.containsReadinessKeyword("look at the window"))
            try assertFalse(VoiceEchoFilter.containsReadinessKeyword("book a table"))
            try assertFalse(VoiceEchoFilter.containsReadinessKeyword("往左挪一点"))
            try assertFalse(VoiceEchoFilter.containsReadinessKeyword("等一下还没准备好"))
            try assertFalse(VoiceEchoFilter.containsReadinessKeyword("   "))
        }
    }
}
