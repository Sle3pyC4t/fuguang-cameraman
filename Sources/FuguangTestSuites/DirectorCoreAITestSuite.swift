import CoreGraphics
import Foundation
import ImageIO
import FuguangCore
import UniformTypeIdentifiers


public enum DirectorCoreAITestSuite {
    public static func runAll(_ runner: inout TestRunner) async {
        await runner.runAsync("DeepSeekClientTests.analyzeViewfinderSendsExactPayloadAndClampsDecision") {
            let capturedRequest = AILockedBox<URLRequest?>(nil)
            let capturedBody = AILockedBox<Data?>(nil)

            let rawModelJSON = """
            {
              "sceneType": "sunset_portrait",
              "compositionScore": 74,
              "tip": "往右移",
              "guideBox": { "x": 0.80, "y": -0.20, "w": 0.50, "h": 0.60 },
              "guidance": {
                "direction": "right",
                "amount": "small",
                "currentSubjectPoint": { "x": 0.42, "y": 0.48 },
                "targetPoint": { "x": 0.52, "y": 0.46 },
                "pitchDeltaDegrees": 0.5,
                "rollDeltaDegrees": 0.0,
                "yawDeltaDegrees": 4.5,
                "shortLabel": "往右移",
                "isAligned": false
              },
              "hardware": {
                "mode": "aperturePriority",
                "zoomFactor": 2.0,
                "evBias": -0.7,
                "targetAperture": 1.8,
                "targetShutterSeconds": null,
                "targetISO": null,
                "whiteBalanceKelvin": 6200,
                "whiteBalanceTint": 5,
                "focusPoint": { "x": 0.51, "y": 1.25 },
                "focusLensPosition": null
              },
              "suggestedPresetName": "温柔日落",
              "livePreviewRecipe": null
            }
            """

            let (client, host, _) = AITestHelpers.makeMockClient { request, body in
                capturedRequest.set(request)
                capturedBody.set(body)
                return try AITestHelpers.makeChatCompletionResponse(content: rawModelJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let inputImage = try AITestHelpers.makeSyntheticPNGData(width: 2000, height: 1000)
            let telemetry = CameraTelemetry(
                iso: 125,
                shutterSeconds: 1.0 / 250.0,
                aperture: 1.48,
                evBias: 0.0,
                exposureTargetOffset: 0.1,
                zoomFactor: 1.0,
                equivalentFocalLengthMM: 24,
                kelvin: 5400,
                tint: 0,
                focusLensPosition: 0.65,
                highlightClipPct: 12.5,
                shadowClipPct: 1.2,
                meanLuma: 0.58
            )

            let decision = try await client.analyzeViewfinder(
                imageData: inputImage,
                telemetry: telemetry,
                capabilities: .iPhone18ProMain,
                userIntent: "把晚霞拍金黄一点"
            )

            let req = try assertNotNil(capturedRequest.get())
            try assertEqual(req.httpMethod, "POST")
            try assertTrue(req.url?.path.hasSuffix("/chat/completions") == true)
            try assertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test-fuguang-key")
            try assertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")

            let bodyData = try assertNotNil(capturedBody.get())
            let jsonObj = try assertNotNil(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            try assertEqual(jsonObj["model"] as? String, "deepseek-flash")
            try assertEqual(jsonObj["max_tokens"] as? Int, 650)
            try assertEqual(try assertNotNil(jsonObj["temperature"] as? Double), 0.1, accuracy: 0.0001)

            let thinking = try assertNotNil(jsonObj["thinking"] as? [String: Any])
            try assertEqual(thinking["type"] as? String, "disabled")
            try assertNil(thinking["reasoning_effort"])

            let responseFormat = try assertNotNil(jsonObj["response_format"] as? [String: Any])
            try assertEqual(responseFormat["type"] as? String, "json_object")

            let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
            try assertEqual(decodedReq.messages.count, 2)
            guard case .parts(let parts) = decodedReq.messages[1].content else {
                try fail("Expected multimodal parts for viewfinder user message")
            }
            try assertEqual(parts.count, 2)
            if case .text(let promptText) = parts[0] {
                try assertTrue(promptText.contains("把晚霞拍金黄一点"))
                try assertTrue(promptText.contains("1.48"))
                try assertTrue(promptText.contains("12.5"))
            } else {
                try fail("Expected text part first")
            }

            if case .imageURL(let imageURL) = parts[1] {
                try assertEqual(imageURL.detail, .low)
                try assertTrue(imageURL.url.hasPrefix("data:image/jpeg;base64,"))
                let dims = try assertNotNil(AITestHelpers.imageDimensions(fromJPEGDataURI: imageURL.url))
                try assertEqual(dims.0, 512)
                try assertEqual(dims.1, 256)
            } else {
                try fail("Expected image_url part second")
            }

            try assertEqual(decision.sceneType, "sunset_portrait")
            try assertEqual(decision.compositionScore, 74)
            try assertEqual(decision.tip, "往右移")
            let guidance = try assertNotNil(decision.guidance)
            try assertEqual(guidance.direction, .right)
            try assertEqual(guidance.amount, .small)
            try assertEqual(guidance.shortLabel, "往右移")
            try assertFalse(guidance.isAligned)
            try assertEqual(guidance.yawDeltaDegrees, 4.5, accuracy: 0.0001)
            try assertEqual(decision.hardware.mode, .aperturePriority)
            try assertEqual(decision.hardware.zoomFactor, 2.0)
            try assertEqual(decision.hardware.evBias, -0.7)
            try assertEqual(decision.hardware.targetAperture, 1.8)
            try assertEqual(decision.hardware.whiteBalanceKelvin, 6200)
            try assertEqual(decision.hardware.focusPoint, NormalizedPoint(x: 0.51, y: 1.0))
            let guideBox = try assertNotNil(decision.guideBox)
            try assertEqual(guideBox.x, 0.80, accuracy: 0.0001)
            try assertEqual(guideBox.y, 0.0, accuracy: 0.0001)
            try assertEqual(guideBox.w, 0.20, accuracy: 0.0001)
            let usage = await client.lastUsage
            try assertEqual(usage?.totalTokens, 460)
        }

        await runner.runAsync("DeepSeekClientTests.directorRequestCoordinatorCancelsSupersededRequest") {
            let (client, host, _) = AITestHelpers.makeMockClient { request, body in
                let bodyText = String(data: body, encoding: .utf8) ?? ""
                if bodyText.contains("FIRST_FRAME") {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    return try AITestHelpers.makeChatCompletionResponse(
                        content: #"{"sceneType":"stale_first","compositionScore":10,"tip":"old"}"#,
                        url: request.url!
                    )
                } else {
                    try await Task.sleep(nanoseconds: 20_000_000)
                    return try AITestHelpers.makeChatCompletionResponse(
                        content: #"{"sceneType":"fresh_second","compositionScore":95,"tip":"new"}"#,
                        url: request.url!
                    )
                }
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let coordinator = DirectorRequestCoordinator(client: client)
            let img = try AITestHelpers.makeSyntheticPNGData(width: 320, height: 240)

            let firstTask = Task<DirectorDecision, Error> {
                try await coordinator.requestAnalysis(
                    imageData: img,
                    telemetry: .neutral,
                    capabilities: .iPhone18ProMain,
                    userIntent: "FIRST_FRAME"
                )
            }

            try await Task.sleep(nanoseconds: 50_000_000)

            let secondDecision = try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: "SECOND_FRAME"
            )

            try assertEqual(secondDecision.sceneType, "fresh_second")
            try assertEqual(secondDecision.compositionScore, 95)

            do {
                _ = try await firstTask.value
                try fail("Expected first superseded request to be cancelled")
            } catch let error as DeepSeekError {
                try assertEqual(error, .cancelled)
            } catch is CancellationError {
                // Acceptable
            }
        }

        await runner.runAsync("DeepSeekClientTests.spatialGuidanceClampingAutoAlignAndJargonSanitization") {
            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)

            let jargonJSON = """
            {
              "sceneType": "street_portrait",
              "compositionScore": 65,
              "tip": "按三分法黄金分割调整构图和高光曝光",
              "guidance": {
                "direction": "left",
                "amount": "medium",
                "currentSubjectPoint": { "x": 1.4, "y": -0.2 },
                "targetPoint": { "x": -0.3, "y": 1.5 },
                "pitchDeltaDegrees": 65.0,
                "rollDeltaDegrees": -90.0,
                "yawDeltaDegrees": -42.0,
                "shortLabel": "三分法构图",
                "isAligned": false
              },
              "hardware": { "mode": "autoWithBias", "evBias": -0.3 }
            }
            """
            let (jargonClient, jargonHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: jargonJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: jargonHost) }

            let sanitized = try await jargonClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let g1 = try assertNotNil(sanitized.guidance)
            try assertEqual(g1.direction, .left)
            try assertEqual(g1.amount, .medium)
            try assertEqual(g1.shortLabel, "往左移")
            try assertEqual(sanitized.tip, "往左移")
            try assertFalse(PromptBuilder.containsBannedJargon(g1.shortLabel))
            try assertFalse(PromptBuilder.containsBannedJargon(sanitized.tip))
            try assertEqual(g1.pitchDeltaDegrees, 30.0, accuracy: 0.0001)
            try assertEqual(g1.rollDeltaDegrees, -30.0, accuracy: 0.0001)
            try assertEqual(g1.yawDeltaDegrees, -30.0, accuracy: 0.0001)
            try assertEqual(g1.currentSubjectPoint, NormalizedPoint(x: 1.0, y: 0.0))
            try assertEqual(g1.targetPoint, NormalizedPoint(x: 0.0, y: 1.0))

            let alignedJSON = """
            {
              "sceneType": "portrait",
              "compositionScore": 142,
              "tip": "往右移一点",
              "guidance": {
                "direction": "right",
                "amount": "small",
                "pitchDeltaDegrees": 4.0,
                "rollDeltaDegrees": 0.0,
                "yawDeltaDegrees": 5.0,
                "shortLabel": "往右移",
                "isAligned": false
              },
              "hardware": { "mode": "autoWithBias" }
            }
            """
            let (alignedClient, alignedHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: alignedJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: alignedHost) }

            let aligned = try await alignedClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            try assertEqual(aligned.compositionScore, 100)
            let g2 = try assertNotNil(aligned.guidance)
            try assertEqual(g2.direction, .holdStill)
            try assertEqual(g2.amount, .none)
            try assertTrue(g2.isAligned)
            try assertEqual(g2.shortLabel, "完美")
            try assertEqual(aligned.tip, "完美")
        }

        runner.run("DeepSeekClientTests.promptsEnforceV2SpatialGuidanceAndBanJargon") {
            let directorPrompt = PromptBuilder.directorSystemPrompt
            for requiredToken in [
                "defects", "reasonShort", "recommendedZoomFactor",
                "zoomIn", "zoomOut",
                "guidance", "shortLabel", "isAligned",
                "currentSubjectPoint", "targetPoint",
                "pitchDeltaDegrees", "rollDeltaDegrees", "yawDeltaDegrees",
                "compositionScore >= 88", "12–18°"
            ] {
                try assertTrue(
                    directorPrompt.contains(requiredToken),
                    "directorSystemPrompt missing token: \(requiredToken)"
                )
            }
            try assertFalse(
                directorPrompt.contains("4.5"),
                "directorSystemPrompt must not anchor tiny 4.5° shifts"
            )
            let schemaMarker = try assertNotNil(directorPrompt.range(of: "REQUIRED JSON SCHEMA"))
            let schemaSection = String(directorPrompt[schemaMarker.upperBound...])
            let defectsIdx = try assertNotNil(schemaSection.range(of: "\"defects\"")).lowerBound
            let scoreIdx = try assertNotNil(schemaSection.range(of: "\"compositionScore\"")).lowerBound
            let guidanceIdx = try assertNotNil(schemaSection.range(of: "\"guidance\"")).lowerBound
            try assertTrue(defectsIdx < scoreIdx && scoreIdx < guidanceIdx)

            for lutID in ["fuji_classic_chrome", "kodak_portra_400", "ricoh_positive", "cinestill_800t", "leica_monochrom"] {
                try assertTrue(
                    PromptBuilder.darkroomSystemPrompt.contains(lutID),
                    "darkroomSystemPrompt missing 3D LUT id: \(lutID)"
                )
            }

            for jargon in PromptBuilder.bannedPhotographyJargon {
                try assertTrue(
                    directorPrompt.contains(jargon),
                    "directorSystemPrompt must explicitly ban jargon: \(jargon)"
                )
            }
            for direction in MoveDirection.allCases {
                try assertTrue(
                    directorPrompt.contains(direction.defaultShortLabel),
                    "directorSystemPrompt missing allowed label: \(direction.defaultShortLabel)"
                )
            }

            let directorMarker = try assertNotNil(directorPrompt.range(of: "EXAMPLE OUTPUT:"))
            let directorExample = try JSONSanitizer.decode(
                DirectorDecision.self,
                from: String(directorPrompt[directorMarker.upperBound...])
            )
            let exampleGuidance = try assertNotNil(directorExample.guidance)
            try assertEqual(directorExample.tip, exampleGuidance.shortLabel)
            try assertFalse(directorExample.defects.isEmpty)
            try assertFalse(exampleGuidance.isAligned)
            try assertTrue(abs(exampleGuidance.yawDeltaDegrees) >= 10.0)
            try assertFalse(PromptBuilder.containsBannedJargon(exampleGuidance.shortLabel))
            try assertFalse(PromptBuilder.containsBannedJargon(directorExample.tip))
            if let reason = directorExample.reasonShort {
                try assertFalse(PromptBuilder.containsBannedJargon(reason))
                try assertLessThanOrEqual(reason.count, 10)
            }
            try assertNil(directorExample.hardware.zoomFactor)

            let darkroomMarker = try assertNotNil(PromptBuilder.darkroomSystemPrompt.range(of: "EXAMPLE OUTPUT:"))
            let darkroomExample = try JSONSanitizer.decode(
                ColorRecipe.self,
                from: String(PromptBuilder.darkroomSystemPrompt[darkroomMarker.upperBound...])
            )
            try assertEqual(darkroomExample.film.lutID, "fuji_classic_chrome")
            try assertFalse(PromptBuilder.containsBannedJargon(darkroomExample.styleName))
            try assertFalse(PromptBuilder.containsBannedJargon(darkroomExample.explanation))

            let burstMarker = try assertNotNil(PromptBuilder.burstSelectionSystemPrompt.range(of: "EXAMPLE OUTPUT:"))
            let burstExample = try JSONSanitizer.decode(
                BurstSelectionResult.self,
                from: String(PromptBuilder.burstSelectionSystemPrompt[burstMarker.upperBound...])
            )
            try assertFalse(PromptBuilder.containsBannedJargon(burstExample.summary))
            for rank in burstExample.rankings {
                try assertFalse(PromptBuilder.containsBannedJargon(rank.note))
            }
        }

        await runner.runAsync("DeepSeekClientTests.directorSessionContextInjectedWithoutDuplicateImages") {
            let capturedBodies = AILockedBox<[Data]>([])
            let callIndex = AILockedBox<Int>(0)

            let turn1JSON = """
            {
              "sceneType": "sunset_portrait",
              "compositionScore": 72,
              "tip": "往左移",
              "guidance": {
                "direction": "left",
                "amount": "small",
                "yawDeltaDegrees": -4.0,
                "shortLabel": "往左移",
                "isAligned": false
              },
              "hardware": { "mode": "autoWithBias", "evBias": -0.5, "whiteBalanceKelvin": 6100 }
            }
            """

            let turn2JSON = """
            {
              "sceneType": "sunset_portrait",
              "compositionScore": 75,
              "tip": "举高点",
              "guidance": {
                "direction": "up",
                "amount": "small",
                "pitchDeltaDegrees": 3.5,
                "shortLabel": "举高点",
                "isAligned": false
              },
              "hardware": { "mode": "autoWithBias", "evBias": -0.5, "whiteBalanceKelvin": 6100 }
            }
            """

            let (client, host, _) = AITestHelpers.makeMockClient { request, body in
                var bodies = capturedBodies.get()
                bodies.append(body)
                capturedBodies.set(bodies)

                let idx = callIndex.get()
                callIndex.set(idx + 1)
                return try AITestHelpers.makeChatCompletionResponse(
                    content: idx == 0 ? turn1JSON : turn2JSON,
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let clock = AILockedBox<Date>(Date(timeIntervalSince1970: 1_735_100_000))
            let coordinator = DirectorRequestCoordinator(
                client: client,
                nowProvider: { clock.get() }
            )

            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)
            let first = try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: "拍暖一点，显腿长"
            )
            try assertEqual(first.guidance?.direction, .left)

            clock.set(clock.get().addingTimeInterval(3.0))
            let second = try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            try assertEqual(second.guidance?.direction, .up)

            let bodies = capturedBodies.get()
            try assertEqual(bodies.count, 2)

            let decodedTurn2 = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[1])
            try assertEqual(decodedTurn2.messages.count, 2)
            guard case .parts(let parts) = decodedTurn2.messages[1].content else {
                try fail("Expected multimodal parts for turn 2")
            }
            let imageParts = parts.filter {
                if case .imageURL = $0 { return true }
                return false
            }
            try assertEqual(imageParts.count, 1, "Session memory must NEVER duplicate prior images")

            if case .text(let promptText) = parts[0] {
                try assertTrue(promptText.contains("recentSession"))
                try assertTrue(promptText.contains("拍暖一点，显腿长"))
                try assertTrue(promptText.contains("direction=left"))
                try assertTrue(promptText.contains("3s ago"))
            } else {
                try fail("Expected text part first in turn 2")
            }

            try assertTrue(PromptBuilder.directorSystemPrompt.contains("recentSession"))
            try assertTrue(PromptBuilder.directorSystemPrompt.contains("NEVER flip-flop"))
        }

        runner.run("DeepSeekClientTests.directorSessionMemoryExpirationAndSlidingWindow") {
            var memory = DirectorSessionMemory()
            let t0 = Date(timeIntervalSince1970: 1_735_200_000)

            for idx in 0..<6 {
                let decision = DirectorDecision(
                    sceneType: "scene_\(idx)",
                    compositionScore: 70 + idx,
                    tip: "往左移",
                    guidance: SpatialGuidance(direction: .left, amount: .small, yawDeltaDegrees: -4.0, shortLabel: "往左移", isAligned: false)
                )
                memory.record(
                    decision: decision,
                    userIntent: idx == 0 ? "暖色胶片" : nil,
                    now: t0.addingTimeInterval(Double(idx) * 2.0)
                )
            }

            let snapAt12s = memory.snapshot(now: t0.addingTimeInterval(12.0))
            try assertEqual(snapAt12s.recentTurns.count, 4)
            try assertEqual(snapAt12s.recentTurns.first?.sceneType, "scene_2")
            try assertEqual(snapAt12s.recentTurns.last?.sceneType, "scene_5")
            try assertEqual(snapAt12s.activeUserPreference, "暖色胶片")

            let snapAt95s = memory.snapshot(now: t0.addingTimeInterval(95.0))
            try assertEqual(snapAt95s.recentTurns.map(\.sceneType), ["scene_3", "scene_4", "scene_5"])
            try assertEqual(snapAt95s.activeUserPreference, "暖色胶片")

            let snapAt101s = memory.snapshot(now: t0.addingTimeInterval(101.0))
            try assertTrue(snapAt101s.recentTurns.isEmpty)
            try assertEqual(snapAt101s.activeUserPreference, "暖色胶片")

            let snapAt181s = memory.snapshot(now: t0.addingTimeInterval(181.0))
            try assertTrue(snapAt181s.isEmpty)
        }

        await runner.runAsync("DeepSeekClientTests.directorSessionFlipFlopDampenerAndGrossOvershoot") {
            var memory = DirectorSessionMemory()
            let t0 = Date(timeIntervalSince1970: 1_735_300_000)

            let leftDecision = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 72,
                tip: "往左移",
                guidance: SpatialGuidance(direction: .left, amount: .small, yawDeltaDegrees: -4.0, shortLabel: "往左移", isAligned: false)
            )
            memory.record(decision: leftDecision, userIntent: nil, now: t0)

            let rightSmallLowScore = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 45,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 3.5, shortLabel: "往右移", isAligned: false)
            )
            let dampenedLowScore = memory.stabilize(decision: rightSmallLowScore, now: t0.addingTimeInterval(2.0))
            try assertNil(dampenedLowScore.guidance)
            try assertEqual(dampenedLowScore.tip, "")

            let rightSmall = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 71,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 3.5, shortLabel: "往右移", isAligned: false)
            )
            let dampenedSmall = memory.stabilize(decision: rightSmall, now: t0.addingTimeInterval(2.0))
            try assertNil(dampenedSmall.guidance)
            try assertEqual(dampenedSmall.tip, "")

            let rightMediumDecent = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 78,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .medium, yawDeltaDegrees: 6.0, shortLabel: "往右移", isAligned: false)
            )
            let dampenedMedium = memory.stabilize(decision: rightMediumDecent, now: t0.addingTimeInterval(3.0))
            try assertNil(dampenedMedium.guidance)
            try assertEqual(dampenedMedium.tip, "")

            let rightLarge = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 52,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .large, yawDeltaDegrees: 14.0, shortLabel: "往右移", isAligned: false)
            )
            let notDampenedLarge = memory.stabilize(decision: rightLarge, now: t0.addingTimeInterval(2.0))
            try assertEqual(notDampenedLarge.guidance?.direction, .right)
            try assertEqual(notDampenedLarge.guidance?.amount, .large)
            try assertEqual(notDampenedLarge.guidance?.isAligned, false)

            let afterWindow = memory.stabilize(decision: rightSmall, now: t0.addingTimeInterval(11.0))
            try assertEqual(afterWindow.guidance?.direction, .right)
            try assertEqual(afterWindow.guidance?.isAligned, false)

            try assertTrue(DirectorSessionMemory.areOppositeDirections(.up, .down))
            try assertTrue(DirectorSessionMemory.areOppositeDirections(.up, .tiltDown))
            try assertTrue(DirectorSessionMemory.areOppositeDirections(.tiltUp, .down))
            try assertTrue(DirectorSessionMemory.areOppositeDirections(.levelLeft, .levelRight))
            try assertTrue(DirectorSessionMemory.areOppositeDirections(.closer, .back))
            try assertFalse(DirectorSessionMemory.areOppositeDirections(.left, .up))

            let turnCounter = AILockedBox<Int>(0)
            let (client, host, _) = AITestHelpers.makeMockClient { request, _ in
                let idx = turnCounter.get()
                turnCounter.set(idx + 1)
                let payload: String
                if idx == 0 {
                    payload = #"{"sceneType":"street","compositionScore":72,"tip":"往左移","guidance":{"direction":"left","amount":"small","yawDeltaDegrees":-4.0,"shortLabel":"往左移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#
                } else {
                    payload = #"{"sceneType":"street","compositionScore":73,"tip":"往右移","guidance":{"direction":"right","amount":"small","yawDeltaDegrees":3.8,"shortLabel":"往右移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#
                }
                return try AITestHelpers.makeChatCompletionResponse(content: payload, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let clock = AILockedBox<Date>(t0)
            let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
            let img = try AITestHelpers.makeSyntheticPNGData(width: 320, height: 240)

            let d1 = try await coordinator.requestAnalysis(imageData: img, telemetry: .neutral, capabilities: .iPhone16Main)
            try assertEqual(d1.guidance?.direction, .left)

            clock.set(t0.addingTimeInterval(2.0))
            let d2 = try await coordinator.requestAnalysis(imageData: img, telemetry: .neutral, capabilities: .iPhone16Main)
            try assertNil(d2.guidance)
            try assertEqual(d2.tip, "")
        }

        await runner.runAsync("DeepSeekClientTests.directorSessionShutterCapturedAndResetLifecycle") {
            let clock = AILockedBox<Date>(Date(timeIntervalSince1970: 1_735_400_000))
            let (client, host, _) = AITestHelpers.makeMockClient { request, _ in
                let payload = #"{"sceneType":"cafe","compositionScore":70,"tip":"往左移","guidance":{"direction":"left","amount":"small","yawDeltaDegrees":-4.0,"shortLabel":"往左移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#
                return try AITestHelpers.makeChatCompletionResponse(content: payload, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
            let img = try AITestHelpers.makeSyntheticPNGData(width: 320, height: 240)

            _ = try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: "复古暖色调"
            )

            let beforeShutter = await coordinator.currentSessionSnapshot()
            try assertEqual(beforeShutter.recentTurns.count, 1)
            try assertEqual(beforeShutter.activeUserPreference, "复古暖色调")

            await coordinator.recordShutterCaptured()
            let afterShutter = await coordinator.currentSessionSnapshot()
            try assertTrue(afterShutter.recentTurns.isEmpty)
            try assertEqual(afterShutter.activeUserPreference, "复古暖色调")

            await coordinator.resetSession(preserveUserPreference: true)
            let afterSoftReset = await coordinator.currentSessionSnapshot()
            try assertEqual(afterSoftReset.activeUserPreference, "复古暖色调")

            await coordinator.resetSession()
            let afterFullReset = await coordinator.currentSessionSnapshot()
            try assertTrue(afterFullReset.isEmpty)
            try assertNil(afterFullReset.activeUserPreference)
        }

        await runner.runAsync("DeepSeekClientTests.defectFirstAntiSycophantGuardNeverMarksFlawedFrameAligned") {
            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)

            let sycophantJSON = """
            {
              "defects": ["左侧有窗框遮挡"],
              "compositionScore": 91,
              "reasonShort": "三分法构图曝光不错",
              "sceneType": "window_street",
              "tip": "完美",
              "guidance": {
                "direction": "holdStill",
                "amount": "none",
                "shortLabel": "完美",
                "isAligned": true
              },
              "hardware": { "mode": "autoWithBias" }
            }
            """
            let (client, host, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: sycophantJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let decision = try await client.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(decision.defects, ["左侧有窗框遮挡"])
            try assertLessThanOrEqual(decision.compositionScore, 79)
            let guidance = try assertNotNil(decision.guidance)
            try assertFalse(guidance.isAligned, "Flawed frame with active defects must NEVER be aligned")
            try assertNotEqual(guidance.direction, .holdStill)
            try assertNotEqual(guidance.shortLabel, "完美")
            try assertNotEqual(decision.tip, "完美")
            try assertNil(decision.reasonShort)

            let longReasonJSON = """
            {
              "defects": ["边缘有路灯杆"],
              "compositionScore": 68,
              "reasonShort": "把右边杂乱的路灯杆完全移出画面之外",
              "sceneType": "street",
              "tip": "往左移",
              "guidance": {
                "direction": "left",
                "amount": "medium",
                "yawDeltaDegrees": -14.0,
                "shortLabel": "往左移",
                "isAligned": false
              },
              "hardware": { "mode": "autoWithBias" }
            }
            """
            let (longClient, longHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: longReasonJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: longHost) }

            let capped = try await longClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let reason = try assertNotNil(capped.reasonShort)
            try assertEqual(reason.count, 12)

            var memory = DirectorSessionMemory()
            let t0 = Date(timeIntervalSince1970: 1_735_500_000)
            memory.record(
                decision: DirectorDecision(
                    sceneType: "window_street",
                    compositionScore: 65,
                    tip: "往左移",
                    guidance: SpatialGuidance(direction: .left, amount: .small, yawDeltaDegrees: -8.0, shortLabel: "往左移", isAligned: false),
                    defects: ["左侧有窗框遮挡"]
                ),
                now: t0
            )
            let oppositeWithDefect = DirectorDecision(
                sceneType: "window_street",
                compositionScore: 70,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 8.0, shortLabel: "往右移", isAligned: false),
                defects: ["右侧还有窗框"]
            )
            for round in [0, 1, 2, 3] {
                let stabilized = memory.stabilize(
                    decision: oppositeWithDefect,
                    now: t0.addingTimeInterval(2.0),
                    verificationRound: round
                )
                try assertEqual(stabilized.guidance?.direction, .right)
                try assertEqual(stabilized.guidance?.isAligned, false)
                try assertNotEqual(stabilized.guidance?.shortLabel, "完美")
            }
        }

        await runner.runAsync("DeepSeekClientTests.shutterCapturedAndResetSessionCancelInFlightRequests") {
            let (client, host, _) = AITestHelpers.makeMockClient { request, _ in
                try await Task.sleep(nanoseconds: 2_000_000_000)
                return try AITestHelpers.makeChatCompletionResponse(
                    content: #"{"defects":[],"compositionScore":90,"sceneType":"street","tip":"完美","guidance":{"direction":"holdStill","amount":"none","shortLabel":"完美","isAligned":true},"hardware":{"mode":"autoWithBias"}}"#,
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let coordinator = DirectorRequestCoordinator(client: client)
            let img = try AITestHelpers.makeSyntheticPNGData(width: 320, height: 240)

            let inFlightBeforeShutter = Task<DirectorDecision, Error> {
                try await coordinator.requestAnalysis(
                    imageData: img,
                    telemetry: .neutral,
                    capabilities: .iPhone16Main,
                    userIntent: "暖色调"
                )
            }
            try await Task.sleep(nanoseconds: 40_000_000)
            await coordinator.recordShutterCaptured()

            do {
                _ = try await inFlightBeforeShutter.value
                try fail("Expected in-flight request to be cancelled by recordShutterCaptured()")
            } catch let error as DeepSeekError {
                try assertEqual(error, .cancelled)
            } catch is CancellationError {
                // Acceptable
            }
            let afterShutter = await coordinator.currentSessionSnapshot()
            try assertTrue(afterShutter.recentTurns.isEmpty)

            let inFlightBeforeReset = Task<DirectorDecision, Error> {
                try await coordinator.requestAnalysis(
                    imageData: img,
                    telemetry: .neutral,
                    capabilities: .iPhone16Main,
                    userIntent: "黑白"
                )
            }
            try await Task.sleep(nanoseconds: 40_000_000)
            await coordinator.resetSession()

            do {
                _ = try await inFlightBeforeReset.value
                try fail("Expected in-flight request to be cancelled by resetSession()")
            } catch let error as DeepSeekError {
                try assertEqual(error, .cancelled)
            } catch is CancellationError {
                // Acceptable
            }
            let afterReset = await coordinator.currentSessionSnapshot()
            try assertTrue(afterReset.isEmpty)
        }

        await runner.runAsync("DeepSeekClientTests.preSizedJPEGPassthroughAndDefaultDirectorTimeout") {
            try assertEqual(DeepSeekConfiguration().directorTimeout, 6.5, accuracy: 0.0001)

            let png = try AITestHelpers.makeSyntheticPNGData(width: 800, height: 400)
            let preEncoded = try ImageEncoder.encode(imageData: png, preset: .viewfinder)
            try assertEqual(preEncoded.width, 512)
            try assertEqual(preEncoded.height, 256)

            let passthrough = try ImageEncoder.encodeOrPassthroughJPEG(imageData: preEncoded.jpegData, preset: .viewfinder)
            try assertEqual(passthrough.jpegData, preEncoded.jpegData)
            try assertEqual(passthrough.width, 512)
            try assertEqual(passthrough.height, 256)
            try assertEqual(passthrough.dataURI, preEncoded.dataURI)

            let capturedImageURI = AILockedBox<String?>(nil)
            let (client, host, _) = AITestHelpers.makeMockClient { request, body in
                if let decoded = try? JSONDecoder().decode(DeepSeekChatRequest.self, from: body),
                   case .parts(let parts) = decoded.messages.last?.content {
                    for part in parts {
                        if case .imageURL(let imgURL) = part {
                            capturedImageURI.set(imgURL.url)
                        }
                    }
                }
                return try AITestHelpers.makeChatCompletionResponse(
                    content: #"{"defects":[],"compositionScore":90,"reasonShort":"干净了，正好拍","sceneType":"landscape","tip":"完美","guidance":{"direction":"holdStill","amount":"none","shortLabel":"完美","isAligned":true},"hardware":{"mode":"autoWithBias"}}"#,
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            _ = try await client.analyzeViewfinder(
                imageData: preEncoded.jpegData,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(capturedImageURI.get(), preEncoded.dataURI)

            let largeJPEG = try ImageEncoder.encode(
                imageData: try AITestHelpers.makeSyntheticPNGData(width: 1200, height: 600),
                maxEdge: 1200,
                jpegQuality: 0.75
            )
            let resized = try ImageEncoder.encodeOrPassthroughJPEG(imageData: largeJPEG.jpegData, preset: .viewfinder)
            try assertEqual(resized.width, 512)
            try assertEqual(resized.height, 256)
            try assertNotEqual(resized.jpegData, largeJPEG.jpegData)
        }
    }
}
