import CoreGraphics
import Foundation
import ImageIO
import FuguangCore
import UniformTypeIdentifiers


public enum DirectorSubjectAITestSuite {
    public static func runAll(_ runner: inout TestRunner) async {
        await runner.runAsync("DeepSeekClientTests.verifyOnAlignPassInjectsPriorDefectsAndConfirmsCleanFrame") {
            let capturedBodies = AILockedBox<[Data]>([])
            let callIndex = AILockedBox<Int>(0)

            let initialJSON = """
            {
              "defects": ["左侧有窗框遮挡"],
              "compositionScore": 64,
              "reasonShort": "避开左侧窗框",
              "sceneType": "window_street",
              "tip": "往右移",
              "guidance": {
                "direction": "right",
                "amount": "medium",
                "yawDeltaDegrees": 14.0,
                "shortLabel": "往右移",
                "isAligned": false
              },
              "hardware": { "mode": "autoWithBias", "evBias": -0.3 }
            }
            """

            let verifiedJSON = """
            {
              "defects": [],
              "compositionScore": 91,
              "reasonShort": "干净了，正好拍",
              "sceneType": "window_street",
              "tip": "完美",
              "guidance": {
                "direction": "holdStill",
                "amount": "none",
                "pitchDeltaDegrees": 0.0,
                "rollDeltaDegrees": 0.0,
                "yawDeltaDegrees": 0.0,
                "shortLabel": "完美",
                "isAligned": true
              },
              "hardware": { "mode": "autoWithBias", "evBias": -0.3 }
            }
            """

            let (client, host, _) = AITestHelpers.makeMockClient { request, body in
                var list = capturedBodies.get()
                list.append(body)
                capturedBodies.set(list)
                let idx = callIndex.get()
                callIndex.set(idx + 1)
                return try AITestHelpers.makeChatCompletionResponse(
                    content: idx == 0 ? initialJSON : verifiedJSON,
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let clock = AILockedBox<Date>(Date(timeIntervalSince1970: 1_735_600_000))
            let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)

            let initial = try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(initial.defects, ["左侧有窗框遮挡"])
            try assertEqual(initial.guidance?.direction, .right)

            clock.set(clock.get().addingTimeInterval(2.5))
            let verified = try await coordinator.verifyAlignment(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                verificationRound: 1
            )
            try assertTrue(verified.defects.isEmpty)
            try assertEqual(verified.compositionScore, 91)
            try assertEqual(verified.guidance?.direction, .holdStill)
            try assertEqual(verified.guidance?.isAligned, true)
            try assertEqual(verified.guidance?.shortLabel, "完美")
            try assertEqual(verified.reasonShort, "干净了，正好拍")

            let bodies = capturedBodies.get()
            try assertEqual(bodies.count, 2)
            let verifyReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[1])
            guard case .parts(let parts) = verifyReq.messages[1].content,
                  case .text(let promptText) = parts[0] else {
                try fail("Expected multimodal parts for verification pass")
            }
            try assertTrue(promptText.contains("VERIFY-ON-ALIGN"))
            try assertTrue(promptText.contains("左侧有窗框遮挡"))
            let imageCount = parts.filter {
                if case .imageURL = $0 { return true }
                return false
            }.count
            try assertEqual(imageCount, 1)
        }

        await runner.runAsync("DeepSeekClientTests.antiFakeGreenInvariantAcrossAllVerificationRounds") {
            let callIndex = AILockedBox<Int>(0)
            let responses = [
                #"{"defects":["左侧有窗框遮挡"],"compositionScore":64,"reasonShort":"避开左侧窗框","sceneType":"window_street","tip":"往左移","guidance":{"direction":"left","amount":"small","yawDeltaDegrees":-8.0,"shortLabel":"往左移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#,
                #"{"defects":["右侧还有窗框"],"compositionScore":68,"reasonShort":"避开右侧窗框","sceneType":"window_street","tip":"往右移","guidance":{"direction":"right","amount":"small","yawDeltaDegrees":8.0,"shortLabel":"往右移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#,
                #"{"defects":["左侧窗框还在"],"compositionScore":70,"reasonShort":"避开左侧窗框","sceneType":"window_street","tip":"往左移","guidance":{"direction":"left","amount":"small","yawDeltaDegrees":-8.0,"shortLabel":"往左移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#,
                #"{"defects":["边缘太乱"],"compositionScore":72,"reasonShort":"避开边缘杂物","sceneType":"window_street","tip":"往右移","guidance":{"direction":"right","amount":"small","yawDeltaDegrees":8.0,"shortLabel":"往右移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#
            ]
            let (client, host, _) = AITestHelpers.makeMockClient { request, _ in
                let idx = min(callIndex.get(), responses.count - 1)
                callIndex.set(idx + 1)
                return try AITestHelpers.makeChatCompletionResponse(content: responses[idx], url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let t0 = Date(timeIntervalSince1970: 1_735_900_000)
            let clock = AILockedBox<Date>(t0)
            let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
            let img = try AITestHelpers.makeSyntheticPNGData(width: 320, height: 240)

            let d0 = try await coordinator.requestAnalysis(imageData: img, telemetry: .neutral, capabilities: .iPhone18ProMain)
            try assertEqual(d0.guidance?.isAligned, false)

            for round in 1...3 {
                clock.set(t0.addingTimeInterval(Double(round) * 1.5))
                let verified = try await coordinator.verifyAlignment(
                    imageData: img,
                    telemetry: .neutral,
                    capabilities: .iPhone18ProMain,
                    verificationRound: round
                )
                try assertFalse(verified.defects.isEmpty)
                try assertEqual(verified.guidance?.isAligned, false)
                try assertNotEqual(verified.guidance?.direction, .holdStill)
                try assertNotEqual(verified.guidance?.shortLabel, "完美")
                try assertNotEqual(verified.tip, "完美")
            }

            var mem = DirectorSessionMemory()
            mem.record(
                decision: DirectorDecision(
                    sceneType: "street",
                    compositionScore: 65,
                    tip: "切2倍更干净",
                    hardware: HardwareControlCommand(mode: .autoWithBias, zoomFactor: 2.0),
                    guidance: SpatialGuidance(direction: .zoomIn, amount: .medium, shortLabel: "切2倍更干净", isAligned: false, recommendedZoomFactor: 2.0),
                    defects: ["边缘杂物"]
                ),
                now: t0
            )
            let zoomOutFlawed = DirectorDecision(
                sceneType: "street",
                compositionScore: 68,
                tip: "换广角",
                hardware: HardwareControlCommand(mode: .autoWithBias, zoomFactor: 0.5),
                guidance: SpatialGuidance(direction: .zoomOut, amount: .small, shortLabel: "换广角", isAligned: false, recommendedZoomFactor: 0.5),
                defects: ["太挤了"]
            )
            for round in [1, 2, 3] {
                let res = mem.stabilize(decision: zoomOutFlawed, now: t0.addingTimeInterval(2.0), verificationRound: round)
                try assertNil(res.hardware.zoomFactor)
                try assertEqual(res.guidance?.direction, .back)
                try assertEqual(res.guidance?.isAligned, false)
                try assertNotEqual(res.guidance?.shortLabel, "完美")
            }
        }

        await runner.runAsync("DeepSeekClientTests.ambiguousClutteredSceneReturnsCandidatesWithNoGuidance") {
            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)
            let ambiguousJSON = """
            {
              "defects": ["画面主角不明确"],
              "subjectStatus": "ambiguous",
              "detectedSubjectName": "街道",
              "detectedSubjectBox": { "x": 0.1, "y": 0.1, "w": 0.8, "h": 0.8 },
              "subjectCandidates": [
                { "id": "bridge", "name": "蓝色天桥", "box": { "x": 0.10, "y": 0.25, "w": 0.70, "h": 0.22 }, "hint": "横跨画面更大气" },
                { "id": "bus", "name": "红色巴士", "box": { "x": 0.55, "y": 0.55, "w": 0.30, "h": 0.28 }, "hint": "切2倍更有港味" },
                { "id": "sign", "name": "街角招牌", "box": { "x": 0.08, "y": 0.12, "w": 0.24, "h": 0.35 }, "hint": "抬头拍更出片" },
                { "id": "extra", "name": "多余候选项", "box": { "x": 0.2, "y": 0.2, "w": 0.1, "h": 0.1 }, "hint": "应被裁掉" }
              ],
              "compositionScore": 84,
              "reasonShort": "请点选你想拍的主角",
              "sceneType": "cluttered_street",
              "tip": "往左移",
              "guidance": {
                "direction": "left",
                "amount": "small",
                "yawDeltaDegrees": -8.0,
                "shortLabel": "往左移",
                "isAligned": false
              },
              "hardware": { "mode": "autoWithBias", "zoomFactor": 2.0, "evBias": -0.3 }
            }
            """
            let (client, host, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: ambiguousJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let coordinator = DirectorRequestCoordinator(client: client)
            let decision = try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain
            )

            try assertEqual(decision.subjectStatus, .ambiguous)
            try assertEqual(decision.subjectCandidates.count, 3)
            try assertEqual(decision.subjectCandidates[0].name, "蓝色天桥")
            try assertEqual(decision.subjectCandidates[1].name, "红色巴士")
            try assertEqual(decision.subjectCandidates[2].name, "街角招牌")
            try assertNil(decision.guidance)
            try assertEqual(decision.tip, "")
            try assertLessThanOrEqual(decision.compositionScore, 60)
            try assertNil(decision.hardware.zoomFactor)
            try assertNil(decision.detectedSubjectName)
            try assertNil(decision.detectedSubjectBox)
            try assertEqual(decision.reasonShort, "请点选你想拍的主角")
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: decision))

            let snap = await coordinator.currentSessionSnapshot()
            try assertTrue(snap.recentTurns.isEmpty)
        }

        await runner.runAsync("DeepSeekClientTests.selectedSubjectForcesClearInjectsPayloadAndPersistsVerification") {
            let capturedBodies = AILockedBox<[Data]>([])
            let callIndex = AILockedBox<Int>(0)

            let turn1JSON = """
            {
              "defects": ["右侧有杂乱路灯"],
              "subjectStatus": "ambiguous",
              "detectedSubjectName": null,
              "detectedSubjectBox": null,
              "subjectCandidates": [
                { "id": "other", "name": "远处大楼", "box": { "x": 0.1, "y": 0.1, "w": 0.3, "h": 0.4 }, "hint": "忽略" }
              ],
              "compositionScore": 66,
              "reasonShort": "避开右侧路灯",
              "sceneType": "street_bridge",
              "tip": "往左移",
              "guidance": {
                "direction": "left",
                "amount": "medium",
                "yawDeltaDegrees": -14.0,
                "shortLabel": "往左移",
                "isAligned": false
              },
              "hardware": { "mode": "autoWithBias", "focusPoint": null }
            }
            """

            let turn2JSON = """
            {
              "defects": [],
              "subjectStatus": "clear",
              "detectedSubjectName": "蓝色天桥",
              "detectedSubjectBox": { "x": 0.18, "y": 0.30, "w": 0.64, "h": 0.24 },
              "subjectCandidates": [],
              "compositionScore": 92,
              "reasonShort": "天桥很舒展，正好拍",
              "sceneType": "street_bridge",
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

            let clock = AILockedBox<Date>(Date(timeIntervalSince1970: 1_736_000_000))
            let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)

            let lassoSelection = UserSubjectSelection(
                name: nil,
                normalizedBox: NormalizedRect(x: 0.20, y: 0.30, w: 0.50, h: 0.25),
                mode: .freehandLasso
            )
            let first = try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                selectedSubject: lassoSelection
            )
            try assertEqual(first.subjectStatus, .clear)
            try assertTrue(first.subjectCandidates.isEmpty)
            try assertEqual(first.detectedSubjectName, "选中主角")
            try assertEqual(first.detectedSubjectBox, lassoSelection.normalizedBox)
            try assertEqual(first.hardware.focusPoint, lassoSelection.normalizedPoint)
            try assertEqual(first.guidance?.direction, .left)

            clock.set(clock.get().addingTimeInterval(2.5))
            let namedSelection = UserSubjectSelection(
                name: "蓝色天桥",
                normalizedBox: NormalizedRect(x: 0.18, y: 0.30, w: 0.64, h: 0.24),
                mode: .candidateTap
            )
            let verified = try await coordinator.verifyAlignment(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                verificationRound: 1,
                selectedSubject: namedSelection
            )
            try assertEqual(verified.subjectStatus, .clear)
            try assertEqual(verified.detectedSubjectName, "蓝色天桥")
            try assertTrue(GuidanceStateMachine.shouldAcceptVerificationPass(decision: verified))

            let bodies = capturedBodies.get()
            try assertEqual(bodies.count, 2)

            let req1 = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[0])
            guard case .parts(let parts1) = req1.messages[1].content,
                  case .text(let text1) = parts1[0] else {
                try fail("Expected multimodal parts in turn 1")
            }
            try assertTrue(text1.contains("selectedSubject"))
            try assertTrue(text1.contains("golden highlight box"))
            try assertTrue(text1.contains("freehandLasso"))

            let req2 = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[1])
            guard case .parts(let parts2) = req2.messages[1].content,
                  case .text(let text2) = parts2[0] else {
                try fail("Expected multimodal parts in turn 2")
            }
            try assertTrue(text2.contains("VERIFY-ON-ALIGN"))
            try assertTrue(text2.contains("subject=\"选中主角\""))
            try assertTrue(text2.contains("蓝色天桥"))
            let imageCount2 = parts2.filter {
                if case .imageURL = $0 { return true }
                return false
            }.count
            try assertEqual(imageCount2, 1)
        }

        await runner.runAsync("DeepSeekClientTests.ambiguousEmptyCandidatesFallbackAndJargonSanitization") {
            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)

            let emptyCandJSON = """
            {
              "defects": [],
              "subjectStatus": "ambiguous",
              "detectedSubjectName": "三分法主体",
              "subjectCandidates": [
                { "id": "bad", "name": "三分法构图", "box": { "x": 0.2, "y": 0.2, "w": 0.3, "h": 0.3 }, "hint": "调高ISO曝光" }
              ],
              "compositionScore": 95,
              "reasonShort": "完美",
              "sceneType": "desk",
              "tip": "完美",
              "guidance": {
                "direction": "holdStill",
                "amount": "none",
                "shortLabel": "完美",
                "isAligned": true
              },
              "hardware": { "mode": "autoWithBias", "zoomFactor": 2.0 }
            }
            """
            let (emptyClient, emptyHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: emptyCandJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: emptyHost) }

            let fallback = try await emptyClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(fallback.subjectStatus, .clear)
            try assertTrue(fallback.subjectCandidates.isEmpty)
            try assertNil(fallback.detectedSubjectName)
            try assertLessThanOrEqual(fallback.compositionScore, 60)
            try assertNil(fallback.guidance)
            try assertEqual(fallback.tip, "")
            try assertNil(fallback.hardware.zoomFactor)
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: fallback))

            let mixedCandJSON = """
            {
              "defects": ["画面主角不明确"],
              "subjectStatus": "ambiguous",
              "subjectCandidates": [
                { "id": "cat", "name": "窗台黑猫", "box": { "x": 0.2, "y": 0.2, "w": 0.3, "h": 0.3 }, "hint": "大光圈浅景深更美" },
                { "id": "cup", "name": "桌角咖啡", "box": { "x": 0.6, "y": 0.6, "w": 0.2, "h": 0.2 }, "hint": "凑近拍更有氛围" }
              ],
              "compositionScore": 55,
              "reasonShort": "请点选你想拍的主角",
              "sceneType": "cafe",
              "tip": "",
              "guidance": null,
              "hardware": { "mode": "autoWithBias" }
            }
            """
            let (mixedClient, mixedHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: mixedCandJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: mixedHost) }

            let mixed = try await mixedClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(mixed.subjectStatus, .ambiguous)
            try assertEqual(mixed.subjectCandidates.count, 2)
            try assertEqual(mixed.subjectCandidates[0].name, "窗台黑猫")
            try assertEqual(mixed.subjectCandidates[0].hint, "")
            try assertEqual(mixed.subjectCandidates[1].name, "桌角咖啡")
            try assertEqual(mixed.subjectCandidates[1].hint, "凑近拍更有氛围")

            for token in ["subjectStatus", "detectedSubjectName", "detectedSubjectBox", "subjectCandidates", "selectedSubject", "ambiguous"] {
                try assertTrue(PromptBuilder.directorSystemPrompt.contains(token), "directorSystemPrompt missing V2.4 token: \(token)")
            }
        }

        await runner.runAsync("DeepSeekClientTests.verifyOnAlignPreservesTrackedSubjectAndBlocksAmbiguousBounce") {
            let capturedBodies = AILockedBox<[Data]>([])
            let callIndex = AILockedBox<Int>(0)

            let turn0JSON = """
            {
              "defects": ["左侧有窗框遮挡"],
              "subjectStatus": "clear",
              "detectedSubjectName": "红色巴士",
              "detectedSubjectBox": { "x": 0.40, "y": 0.45, "w": 0.32, "h": 0.30 },
              "subjectCandidates": [],
              "compositionScore": 64,
              "reasonShort": "避开左侧窗框",
              "sceneType": "cluttered_street",
              "tip": "往右移",
              "guidance": {
                "direction": "right",
                "amount": "medium",
                "yawDeltaDegrees": 14.0,
                "shortLabel": "往右移",
                "isAligned": false
              },
              "hardware": { "mode": "autoWithBias" }
            }
            """

            let turn1AmbiguousBounceJSON = """
            {
              "defects": ["画面主角不明确"],
              "subjectStatus": "ambiguous",
              "detectedSubjectName": null,
              "subjectCandidates": [
                { "id": "b1", "name": "蓝色天桥", "box": { "x": 0.1, "y": 0.2, "w": 0.7, "h": 0.2 }, "hint": "大气" }
              ],
              "compositionScore": 55,
              "reasonShort": "请点选你想拍的主角",
              "sceneType": "cluttered_street",
              "tip": "",
              "guidance": null,
              "hardware": { "mode": "autoWithBias", "zoomFactor": 2.0 }
            }
            """

            let turn2CleanJSON = """
            {
              "defects": [],
              "subjectStatus": "clear",
              "detectedSubjectName": null,
              "subjectCandidates": [],
              "compositionScore": 91,
              "reasonShort": "干净了，正好拍",
              "sceneType": "cluttered_street",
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

            let (client, host, _) = AITestHelpers.makeMockClient { request, body in
                var bodies = capturedBodies.get()
                bodies.append(body)
                capturedBodies.set(bodies)
                let idx = callIndex.get()
                callIndex.set(idx + 1)
                let content = idx == 0 ? turn0JSON : (idx == 1 ? turn1AmbiguousBounceJSON : turn2CleanJSON)
                return try AITestHelpers.makeChatCompletionResponse(content: content, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let clock = AILockedBox<Date>(Date(timeIntervalSince1970: 1_736_100_000))
            let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)

            let busSelection = UserSubjectSelection(
                name: "红色巴士",
                normalizedBox: NormalizedRect(x: 0.40, y: 0.45, w: 0.32, h: 0.30),
                mode: .candidateTap
            )
            let d0 = try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                selectedSubject: busSelection
            )
            try assertEqual(d0.detectedSubjectName, "红色巴士")

            clock.set(clock.get().addingTimeInterval(2.0))
            let v1 = try await coordinator.verifyAlignment(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                verificationRound: 1,
                selectedSubject: nil
            )
            try assertEqual(v1.subjectStatus, .clear)
            try assertTrue(v1.subjectCandidates.isEmpty)
            try assertEqual(v1.detectedSubjectName, "红色巴士")
            try assertNil(v1.guidance)
            try assertLessThanOrEqual(v1.compositionScore, 60)
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: v1))

            let bodies = capturedBodies.get()
            let v1Req = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[1])
            guard case .parts(let v1Parts) = v1Req.messages[1].content,
                  case .text(let v1Prompt) = v1Parts[0] else {
                try fail("Expected multimodal parts for verification pass")
            }
            try assertTrue(v1Prompt.contains("VERIFY-ON-ALIGN"))
            try assertTrue(v1Prompt.contains("红色巴士"))
            try assertTrue(v1Prompt.contains("NEVER revert to \"ambiguous\""))
            try assertFalse(v1Prompt.contains("return subjectStatus=\"ambiguous\""))

            clock.set(clock.get().addingTimeInterval(2.0))
            let v2 = try await coordinator.verifyAlignment(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                verificationRound: 2,
                selectedSubject: nil
            )
            try assertEqual(v2.subjectStatus, .clear)
            try assertEqual(v2.detectedSubjectName, "红色巴士")
            try assertTrue(GuidanceStateMachine.shouldAcceptVerificationPass(decision: v2))
        }

        await runner.runAsync("DeepSeekClientTests.v30ProtocolACinemaLookHiddenFrameAndOpticalIntent") {
            let img = try AITestHelpers.makeSyntheticPNGData(width: 480, height: 360)

            let richJSON = """
            {
              "defects": [],
              "subjectStatus": "clear",
              "detectedSubjectName": "霓虹招牌",
              "detectedSubjectBox": { "x": 0.30, "y": 0.25, "w": 0.40, "h": 0.45 },
              "subjectCandidates": [],
              "compositionScore": 91,
              "reasonShort": "夜色氛围正好",
              "sceneType": "night_neon",
              "tip": "完美",
              "guidance": {
                "direction": "holdStill",
                "amount": "none",
                "shortLabel": "完美",
                "isAligned": true
              },
              "cinemaLook": {
                "lutID": "cinestill_800t",
                "lutIntensity": 0.92,
                "halation": 0.34,
                "grain": 0.16,
                "exposureDelta": -0.35,
                "contrast": 1.08,
                "highlightsDelta": -0.30,
                "shadowsDelta": 0.12,
                "temperatureDelta": -240,
                "tintDelta": 6,
                "vibrance": 0.10,
                "vignette": 0.20,
                "moodCaption": "雨夜青橙 · 压光留霓虹"
              },
              "hiddenFrame": {
                "box": { "x": 0.32, "y": 0.24, "w": 0.36, "h": 0.42 },
                "recommendedZoom": 3.8,
                "recommendedAspect": "2.39:1",
                "tag": "4× 电影感",
                "reasonShort": "切掉路人更有电影味"
              },
              "hardware": {
                "mode": "aperturePriority",
                "evBias": -0.4,
                "opticalIntent": "starburst"
              },
              "suggestedPresetName": "港风青橙"
            }
            """
            let (richClient, richHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: richJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: richHost) }

            let proDecision = try await richClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            let look = try assertNotNil(proDecision.cinemaLook)
            try assertEqual(look.lutID, "cinestill_800t")
            try assertEqual(look.halation, 0.34, accuracy: 0.0001)
            try assertEqual(look.moodCaption, "雨夜青橙 · 压光留霓虹")
            let lookRecipe = look.toColorRecipe()
            try assertEqual(lookRecipe.film.lutID, "cinestill_800t")
            try assertEqual(lookRecipe.film.halationAmount, 0.34, accuracy: 0.0001)
            try assertEqual(proDecision.hardware.opticalIntent, .starburst)

            let proHidden = try assertNotNil(proDecision.hiddenFrame)
            try assertEqual(proHidden.recommendedZoom, 4.0, accuracy: 0.0001)
            try assertEqual(proHidden.recommendedAspect, .ratio239x100)
            try assertEqual(proHidden.tag, "4× 电影感")
            try assertEqual(proHidden.reasonShort, "切掉路人更有电影味")

            let baseDecision = try await richClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let baseHidden = try assertNotNil(baseDecision.hiddenFrame)
            try assertEqual(baseHidden.recommendedZoom, 2.0, accuracy: 0.0001)

            let verifyDecision = try await richClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil,
                sessionContext: nil,
                isVerificationPass: true,
                selectedSubject: nil
            )
            try assertNil(verifyDecision.hiddenFrame)
            try assertNotNil(verifyDecision.cinemaLook)

            let noisyJSON = """
            {
              "defects": [],
              "subjectStatus": "clear",
              "detectedSubjectName": "白咖啡杯",
              "compositionScore": 90,
              "reasonShort": "正好拍",
              "sceneType": "cafe",
              "tip": "完美",
              "guidance": { "direction": "holdStill", "amount": "none", "shortLabel": "完美", "isAligned": true },
              "cinemaLook": {
                "lutID": "hallucinated_vintage_lut",
                "lutIntensity": 2.5,
                "halation": 3.0,
                "grain": 1.8,
                "exposureDelta": -4.0,
                "contrast": 3.5,
                "highlightsDelta": -2.0,
                "shadowsDelta": 2.0,
                "temperatureDelta": 5000,
                "tintDelta": -99,
                "vibrance": 2.0,
                "vignette": 1.5,
                "moodCaption": "高光过曝三分法构图"
              },
              "hiddenFrame": {
                "box": { "x": 0.45, "y": 0.45, "w": 0.08, "h": 0.08 },
                "recommendedZoom": 2.0,
                "recommendedAspect": "16:9",
                "tag": "焦段景深",
                "reasonShort": "三分法构图"
              },
              "hardware": { "mode": "autoWithBias", "opticalIntent": "bokeh" }
            }
            """
            let (noisyClient, noisyHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: noisyJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: noisyHost) }

            let noisy = try await noisyClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            let clampedLook = try assertNotNil(noisy.cinemaLook)
            try assertEqual(clampedLook.lutID, "")
            try assertEqual(clampedLook.lutIntensity, 1.0, accuracy: 0.0001)
            try assertEqual(clampedLook.halation, 0.65, accuracy: 0.0001)
            try assertEqual(clampedLook.grain, 0.35, accuracy: 0.0001)
            try assertEqual(clampedLook.exposureDelta, -1.2, accuracy: 0.0001)
            try assertEqual(clampedLook.contrast, 1.30, accuracy: 0.0001)
            try assertFalse(PromptBuilder.containsBannedJargon(clampedLook.moodCaption))
            try assertNil(noisy.hiddenFrame)
            try assertEqual(noisy.hardware.opticalIntent, .bokeh)

            let noopHiddenJSON = """
            {
              "defects": [],
              "subjectStatus": "clear",
              "detectedSubjectName": "人物",
              "compositionScore": 89,
              "sceneType": "selfie",
              "tip": "完美",
              "guidance": { "direction": "holdStill", "amount": "none", "shortLabel": "完美", "isAligned": true },
              "cinemaLook": { "lutID": "dna_custom_film_01", "lutIntensity": 0.85, "moodCaption": "私人暖胶片" },
              "hiddenFrame": {
                "box": { "x": 0.20, "y": 0.20, "w": 0.60, "h": 0.60 },
                "recommendedZoom": 1.0,
                "recommendedAspect": "original",
                "tag": "1× 原画",
                "reasonShort": "维持原样"
              },
              "hardware": { "mode": "autoWithBias", "opticalIntent": "edgeToEdgeSharp" }
            }
            """
            let frontCaps = CameraCapabilityProfile(
                deviceClass: "FrontCamera",
                availableZoomFactors: [1.0],
                minISO: 50,
                maxISO: 3200,
                minShutterSeconds: 1.0 / 4000.0,
                maxShutterSeconds: 1.0 / 15.0,
                supportsVariableAperture: false,
                supportedApertureStops: [],
                fixedAperture: 1.9,
                supportsProRAW: false
            )
            let (noopClient, noopHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: noopHiddenJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: noopHost) }

            let frontDecision = try await noopClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: frontCaps,
                userIntent: nil
            )
            try assertEqual(frontDecision.cinemaLook?.lutID, "dna_custom_film_01")
            try assertNil(frontDecision.hiddenFrame)
            try assertEqual(frontDecision.hardware.opticalIntent, .edgeToEdgeSharp)

            let ambiguousWithHiddenJSON = """
            {
              "defects": ["画面主角不明确"],
              "subjectStatus": "ambiguous",
              "subjectCandidates": [
                { "id": "a", "name": "红色巴士", "box": { "x": 0.2, "y": 0.2, "w": 0.3, "h": 0.3 }, "hint": "切2倍突出" }
              ],
              "compositionScore": 55,
              "sceneType": "street",
              "tip": "",
              "guidance": null,
              "hiddenFrame": {
                "box": { "x": 0.20, "y": 0.20, "w": 0.50, "h": 0.50 },
                "recommendedZoom": 2.0,
                "recommendedAspect": "16:9",
                "tag": "2× 电影感",
                "reasonShort": "更紧凑"
              },
              "hardware": { "mode": "autoWithBias" }
            }
            """
            let (ambigClient, ambigHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: ambiguousWithHiddenJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: ambigHost) }

            let ambigDecision = try await ambigClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            try assertEqual(ambigDecision.subjectStatus, .ambiguous)
            try assertNil(ambigDecision.hiddenFrame)

            let directorMarker = try assertNotNil(PromptBuilder.directorSystemPrompt.range(of: "EXAMPLE OUTPUT:"))
            let directorEx = try JSONSanitizer.decode(
                DirectorDecision.self,
                from: String(PromptBuilder.directorSystemPrompt[directorMarker.upperBound...])
            )
            let exLook = try assertNotNil(directorEx.cinemaLook)
            try assertFalse(PromptBuilder.containsBannedJargon(exLook.moodCaption))
            let exHidden = try assertNotNil(directorEx.hiddenFrame)
            try assertFalse(PromptBuilder.containsBannedJargon(exHidden.tag))
            try assertFalse(PromptBuilder.containsBannedJargon(exHidden.reasonShort))
            try assertEqual(directorEx.hardware.opticalIntent, .freezeMotion)

            let contactMarker = try assertNotNil(PromptBuilder.contactSheetSystemPrompt.range(of: "EXAMPLE OUTPUT:"))
            let contactEx = try JSONSanitizer.decode(
                MasterContactSheetResult.self,
                from: String(PromptBuilder.contactSheetSystemPrompt[contactMarker.upperBound...])
            )
            try assertEqual(contactEx.variants.count, 3)
            try assertFalse(PromptBuilder.containsBannedJargon(contactEx.curatorNote))
            for variant in contactEx.variants {
                try assertFalse(PromptBuilder.containsBannedJargon(variant.title))
                try assertFalse(PromptBuilder.containsBannedJargon(variant.subtitle))
                try assertFalse(PromptBuilder.containsBannedJargon(variant.recipe.styleName))
                try assertFalse(PromptBuilder.containsBannedJargon(variant.recipe.explanation))
            }

            let dnaMarker = try assertNotNil(PromptBuilder.filmDNASystemPrompt.range(of: "EXAMPLE OUTPUT:"))
            let dnaEx = try JSONSanitizer.decode(
                FilmDNARecipe.self,
                from: String(PromptBuilder.filmDNASystemPrompt[dnaMarker.upperBound...])
            )
            try assertEqual(dnaEx.swatches.count, 3)
            try assertFalse(PromptBuilder.containsBannedJargon(dnaEx.name))
            try assertFalse(PromptBuilder.containsBannedJargon(dnaEx.usageNote))
            try assertEqual(dnaEx.preferredOpticalIntent, .starburst)
        }
    }
}
