import CoreGraphics
import Foundation
import ImageIO
import FuguangCore
import UniformTypeIdentifiers


public enum DirectorPhysicsGuardsTestSuite {
    public static func runAll(_ runner: inout TestRunner) async {
        await runner.runAsync("DeepSeekClientTests.smartZoomRecommendationSyncsGuidanceAndHardware") {
            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)
            let zoomJSON = """
            {
              "defects": ["边缘有杂乱窗框", "远处人物太小"],
              "compositionScore": 62,
              "reasonShort": "去掉杂乱边缘",
              "sceneType": "street_bus",
              "tip": "切2倍更干净",
              "guidance": {
                "direction": "zoomIn",
                "amount": "medium",
                "shortLabel": "切2倍更干净",
                "isAligned": false,
                "recommendedZoomFactor": 2.0
              },
              "hardware": {
                "mode": "autoWithBias",
                "zoomFactor": null,
                "evBias": -0.3
              },
              "suggestedPresetName": "理光街头"
            }
            """
            let (client, host, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: zoomJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let decision = try await client.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            let guidance = try assertNotNil(decision.guidance)
            try assertEqual(guidance.direction, .zoomIn)
            try assertEqual(guidance.shortLabel, "切2倍更干净")
            try assertEqual(guidance.recommendedZoomFactor, 2.0)
            try assertEqual(decision.hardware.zoomFactor, 2.0)
            try assertEqual(decision.reasonShort, "去掉杂乱边缘")
            try assertEqual(decision.tip, "切2倍更干净")
            try assertFalse(guidance.isAligned)
        }

        runner.run("DeepSeekClientTests.oppositeZoom12SecondCooldownBlocksPingPongRegardlessOfDefects") {
            var memory = DirectorSessionMemory()
            let t0 = Date(timeIntervalSince1970: 1_735_700_000)

            let zoomInDecision = DirectorDecision(
                sceneType: "window_street",
                compositionScore: 64,
                tip: "切2倍更干净",
                hardware: HardwareControlCommand(mode: .autoWithBias, zoomFactor: 2.0),
                guidance: SpatialGuidance(
                    direction: .zoomIn,
                    amount: .medium,
                    shortLabel: "切2倍更干净",
                    isAligned: false,
                    recommendedZoomFactor: 2.0
                ),
                defects: ["左侧有窗框遮挡"],
                reasonShort: "去掉杂乱边缘"
            )
            memory.record(decision: zoomInDecision, now: t0)
            try assertEqual(memory.snapshot(now: t0).recentTurns.last?.zoomFactor, 2.0)

            let zoomOutWithDefect = DirectorDecision(
                sceneType: "street_bus",
                compositionScore: 66,
                tip: "切0.5倍广角",
                hardware: HardwareControlCommand(mode: .autoWithBias, zoomFactor: 0.5),
                guidance: SpatialGuidance(
                    direction: .zoomOut,
                    amount: .medium,
                    shortLabel: "切0.5倍广角",
                    isAligned: false,
                    recommendedZoomFactor: 0.5
                ),
                defects: ["画面太挤"],
                reasonShort: "装下完整画面"
            )
            let blockedWithDefect = memory.stabilize(decision: zoomOutWithDefect, now: t0.addingTimeInterval(3.0))
            try assertEqual(blockedWithDefect.guidance?.direction, .back)
            try assertEqual(blockedWithDefect.guidance?.shortLabel, "退后点")
            try assertNil(blockedWithDefect.guidance?.recommendedZoomFactor)
            try assertNil(blockedWithDefect.hardware.zoomFactor)

            let zoomOutClean = DirectorDecision(
                sceneType: "street_bus",
                compositionScore: 76,
                tip: "换广角",
                hardware: HardwareControlCommand(mode: .autoWithBias, zoomFactor: 0.5),
                guidance: SpatialGuidance(
                    direction: .zoomOut,
                    amount: .small,
                    shortLabel: "换广角",
                    isAligned: false,
                    recommendedZoomFactor: 0.5
                ),
                defects: []
            )
            let blockedClean = memory.stabilize(decision: zoomOutClean, now: t0.addingTimeInterval(3.0))
            try assertNil(blockedClean.guidance)
            try assertEqual(blockedClean.tip, "")
            try assertNil(blockedClean.hardware.zoomFactor)

            let afterCooldown = memory.stabilize(decision: zoomOutWithDefect, now: t0.addingTimeInterval(13.0))
            try assertEqual(afterCooldown.guidance?.direction, .zoomOut)
            try assertEqual(afterCooldown.hardware.zoomFactor, 0.5)
        }

        await runner.runAsync("DeepSeekClientTests.impossibleZoomRejectedAndDynamicZoomLabelsFormatted") {
            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)

            let frontCamProfile = CameraCapabilityProfile(
                deviceClass: "Front Camera",
                availableZoomFactors: [1.0],
                minISO: 34,
                maxISO: 1600,
                minShutterSeconds: 1.0 / 20_000.0,
                maxShutterSeconds: 1.0,
                supportsVariableAperture: false,
                supportedApertureStops: [],
                fixedAperture: 1.9,
                supportsProRAW: false
            )
            let zoomIn2xJSON = """
            {
              "defects": ["人物太远"],
              "compositionScore": 65,
              "reasonShort": "离近一点更清楚",
              "sceneType": "selfie",
              "tip": "切2倍更干净",
              "guidance": {
                "direction": "zoomIn",
                "amount": "medium",
                "shortLabel": "切2倍更干净",
                "isAligned": false,
                "recommendedZoomFactor": 2.0
              },
              "hardware": { "mode": "autoWithBias", "zoomFactor": 2.0 }
            }
            """
            let (frontClient, frontHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: zoomIn2xJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: frontHost) }

            let frontDecision = try await frontClient.analyzeViewfinder(
                imageData: img,
                telemetry: CameraTelemetry(zoomFactor: 1.0),
                capabilities: frontCamProfile,
                userIntent: nil
            )
            try assertEqual(frontDecision.guidance?.direction, .closer)
            try assertEqual(frontDecision.guidance?.shortLabel, "凑近点")
            try assertNil(frontDecision.guidance?.recommendedZoomFactor)
            try assertNil(frontDecision.hardware.zoomFactor)

            let alreadyMax = try await frontClient.analyzeViewfinder(
                imageData: img,
                telemetry: CameraTelemetry(zoomFactor: 2.0),
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(alreadyMax.guidance?.direction, .closer)
            try assertNil(alreadyMax.hardware.zoomFactor)

            let zoom4xJSON = """
            {
              "defects": ["远处建筑太小"],
              "compositionScore": 64,
              "reasonShort": "拉近拍建筑细节",
              "sceneType": "architecture",
              "tip": "切2倍更干净",
              "guidance": {
                "direction": "zoomIn",
                "amount": "medium",
                "shortLabel": "切2倍更干净",
                "isAligned": false,
                "recommendedZoomFactor": 4.0
              },
              "hardware": { "mode": "autoWithBias", "zoomFactor": null }
            }
            """
            let (proClient, proHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: zoom4xJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: proHost) }

            let proDecision = try await proClient.analyzeViewfinder(
                imageData: img,
                telemetry: CameraTelemetry(zoomFactor: 1.0),
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            try assertEqual(proDecision.guidance?.direction, .zoomIn)
            try assertEqual(proDecision.guidance?.recommendedZoomFactor, 4.0)
            try assertEqual(proDecision.hardware.zoomFactor, 4.0)
            try assertEqual(proDecision.guidance?.shortLabel, "切4倍更干净")
            try assertEqual(proDecision.tip, "切4倍更干净")
        }

        await runner.runAsync("DeepSeekClientTests.sceneChangeGuardRound2CleanupDefectFallbacksAndJargon") {
            var memory = DirectorSessionMemory()
            let t0 = Date(timeIntervalSince1970: 1_735_800_000)
            memory.record(
                decision: DirectorDecision(
                    sceneType: "portrait",
                    compositionScore: 72,
                    tip: "往左移",
                    guidance: SpatialGuidance(direction: .left, amount: .small, yawDeltaDegrees: -8.0, shortLabel: "往左移", isAligned: false)
                ),
                now: t0
            )
            let newSceneOpposite = DirectorDecision(
                sceneType: "cafe_food",
                compositionScore: 73,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 8.0, shortLabel: "往右移", isAligned: false)
            )
            let afterSceneSwitch = memory.stabilize(decision: newSceneOpposite, now: t0.addingTimeInterval(2.0))
            try assertEqual(afterSceneSwitch.guidance?.direction, .right)
            try assertEqual(afterSceneSwitch.guidance?.isAligned, false)

            let sameSceneClean = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 78,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 8.0, shortLabel: "往右移", isAligned: false),
                defects: [],
                reasonShort: "稍微右移一点"
            )
            let dampenedClean = memory.stabilize(decision: sameSceneClean, now: t0.addingTimeInterval(2.0), verificationRound: 2)
            try assertNil(dampenedClean.guidance)
            try assertEqual(dampenedClean.tip, "")
            try assertTrue(dampenedClean.defects.isEmpty)

            let sameSceneDefect = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 73,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 8.0, shortLabel: "往右移", isAligned: false),
                defects: ["右侧还有窗框"],
                reasonShort: "避开右侧窗框"
            )
            let round2StillFlawed = memory.stabilize(decision: sameSceneDefect, now: t0.addingTimeInterval(2.0), verificationRound: 2)
            try assertEqual(round2StillFlawed.guidance?.direction, .right)
            try assertEqual(round2StillFlawed.guidance?.isAligned, false)
            try assertEqual(round2StillFlawed.defects, ["右侧还有窗框"])

            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)
            let tiltedNilGuidanceJSON = """
            {
              "defects": ["画面明显歪了"],
              "compositionScore": 85,
              "reasonShort": "干净了，正好拍",
              "sceneType": "seaside",
              "tip": "完美",
              "guidance": null,
              "hardware": { "mode": "autoWithBias" }
            }
            """
            let (tiltClient, tiltHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: tiltedNilGuidanceJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: tiltHost) }

            let tilted = try await tiltClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(tilted.guidance?.direction, .levelRight)
            try assertEqual(tilted.guidance?.shortLabel, "拿正一点")
            try assertEqual(tilted.guidance?.isAligned, false)
            try assertEqual(tilted.reasonShort, "画面明显歪了")
            try assertLessThanOrEqual(tilted.compositionScore, 79)

            for term in ["水平线", "焦距", "光圈", "快门", "测光", "对焦", "合焦", "EV", "K值", "畸变"] {
                try assertTrue(PromptBuilder.containsBannedJargon("调整\(term)一下"), "Missing banned jargon: \(term)")
            }
        }

        await runner.runAsync("DeepSeekClientTests.v301SpatialDirectionPhysicsGuardFlipsAndBlocksEdgeSuicides") {
            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)

            let rightEdgeSuicideJSON = """
            {
              "defects": ["右侧有杂物遮挡"],
              "subjectStatus": "clear",
              "detectedSubjectName": "白色空调",
              "detectedSubjectBox": { "x": 0.72, "y": 0.25, "w": 0.26, "h": 0.20 },
              "subjectCandidates": [],
              "compositionScore": 64,
              "reasonShort": "避开右侧杂物",
              "sceneType": "indoor_room",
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
            let (rightClient, rightHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: rightEdgeSuicideJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: rightHost) }

            let rightFixed = try await rightClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let rg = try assertNotNil(rightFixed.guidance)
            try assertEqual(rg.direction, .right)
            try assertTrue(rg.yawDeltaDegrees > 0.0)
            try assertEqual(rg.shortLabel, "往右移")
            try assertEqual(rightFixed.tip, "往右移")
            try assertFalse(rg.isAligned)
            try assertEqual(rightFixed.reasonShort, "右侧快切到了，往回带一点")

            let healthyThirdsJSON = """
            {
              "defects": ["左侧空间不够舒展"],
              "subjectStatus": "clear",
              "detectedSubjectName": "窗边人像",
              "detectedSubjectBox": { "x": 0.56, "y": 0.30, "w": 0.24, "h": 0.35 },
              "subjectCandidates": [],
              "compositionScore": 72,
              "reasonShort": "留出左侧空间更舒展",
              "sceneType": "portrait",
              "tip": "往左移",
              "guidance": {
                "direction": "left",
                "amount": "small",
                "yawDeltaDegrees": -8.0,
                "shortLabel": "往左移",
                "isAligned": false
              },
              "hardware": { "mode": "autoWithBias" }
            }
            """
            let (thirdsClient, thirdsHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: healthyThirdsJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: thirdsHost) }

            let thirdsPreserved = try await thirdsClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let tgPreserved = try assertNotNil(thirdsPreserved.guidance)
            try assertEqual(tgPreserved.direction, .left)
            try assertEqual(tgPreserved.shortLabel, "往左移")
            try assertEqual(thirdsPreserved.reasonShort, "留出左侧空间更舒展")

            let leftEdgeJSON = """
            {
              "defects": ["左侧有窗框"],
              "subjectStatus": "clear",
              "detectedSubjectName": "黑猫",
              "detectedSubjectBox": { "x": 0.02, "y": 0.35, "w": 0.24, "h": 0.25 },
              "compositionScore": 65,
              "sceneType": "indoor_room",
              "tip": "往右移",
              "guidance": { "direction": "right", "amount": "medium", "yawDeltaDegrees": 15.0, "shortLabel": "往右移", "isAligned": false },
              "hardware": { "mode": "autoWithBias" }
            }
            """
            let (leftClient, leftHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: leftEdgeJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: leftHost) }

            let leftFixed = try await leftClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let lg = try assertNotNil(leftFixed.guidance)
            try assertEqual(lg.direction, .left)
            try assertTrue(lg.yawDeltaDegrees < 0.0)
            try assertEqual(lg.shortLabel, "往左移")
            try assertEqual(leftFixed.reasonShort, "左侧快切到了，往回带一点")

            let topEdgeJSON = """
            {
              "defects": ["顶部太挤"],
              "subjectStatus": "clear",
              "detectedSubjectName": "吊灯",
              "detectedSubjectBox": { "x": 0.35, "y": 0.03, "w": 0.30, "h": 0.20 },
              "compositionScore": 66,
              "sceneType": "indoor_room",
              "tip": "压低镜头",
              "guidance": { "direction": "tiltDown", "amount": "medium", "pitchDeltaDegrees": -12.0, "shortLabel": "压低镜头", "isAligned": false },
              "hardware": { "mode": "autoWithBias" }
            }
            """
            let (topClient, topHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: topEdgeJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: topHost) }

            let topFixed = try await topClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let tg = try assertNotNil(topFixed.guidance)
            try assertEqual(tg.direction, .tiltUp)
            try assertTrue(tg.pitchDeltaDegrees > 0.0)
            try assertEqual(tg.shortLabel, "抬高镜头")
            try assertEqual(topFixed.reasonShort, "顶部快切到了，往上带一点")

            let bottomEdgeJSON = """
            {
              "defects": ["底部快切掉了"],
              "subjectStatus": "clear",
              "detectedSubjectName": "咖啡杯",
              "detectedSubjectBox": { "x": 0.35, "y": 0.74, "w": 0.30, "h": 0.24 },
              "compositionScore": 66,
              "sceneType": "cafe",
              "tip": "抬高镜头",
              "guidance": { "direction": "tiltUp", "amount": "medium", "pitchDeltaDegrees": 13.0, "shortLabel": "抬高镜头", "isAligned": false },
              "hardware": { "mode": "autoWithBias" }
            }
            """
            let (bottomClient, bottomHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: bottomEdgeJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: bottomHost) }

            let bottomFixed = try await bottomClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let bg = try assertNotNil(bottomFixed.guidance)
            try assertEqual(bg.direction, .tiltDown)
            try assertTrue(bg.pitchDeltaDegrees < 0.0)
            try assertEqual(bg.shortLabel, "压低镜头")
            try assertEqual(bottomFixed.reasonShort, "底部快切到了，往下带一点")

            let downOnTopJSON = topEdgeJSON.replacingOccurrences(of: "\"tiltDown\"", with: "\"down\"")
            let (downTopClient, downTopHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: downOnTopJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: downTopHost) }
            let downTopFixed = try await downTopClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(downTopFixed.guidance?.direction, .tiltUp)
            try assertTrue((downTopFixed.guidance?.pitchDeltaDegrees ?? 0) > 0.0)

            let upOnBottomJSON = bottomEdgeJSON.replacingOccurrences(of: "\"tiltUp\"", with: "\"up\"")
            let (upBottomClient, upBottomHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: upOnBottomJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: upBottomHost) }
            let upBottomFixed = try await upBottomClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(upBottomFixed.guidance?.direction, .tiltDown)
            try assertTrue((upBottomFixed.guidance?.pitchDeltaDegrees ?? 0) < 0.0)

            var memory = DirectorSessionMemory()
            let t0 = Date(timeIntervalSince1970: 1_736_500_000)
            memory.record(
                decision: DirectorDecision(
                    sceneType: "indoor_room",
                    compositionScore: 68,
                    tip: "往左移",
                    guidance: SpatialGuidance(direction: .left, amount: .small, yawDeltaDegrees: -10, shortLabel: "往左移", isAligned: false),
                    detectedSubjectName: "白色空调",
                    detectedSubjectBox: NormalizedRect(x: 0.58, y: 0.25, w: 0.26, h: 0.20)
                ),
                now: t0
            )
            let rescueStabilized = memory.stabilize(decision: rightFixed, now: t0.addingTimeInterval(2.0))
            try assertEqual(rescueStabilized.guidance?.direction, .right)
        }

        await runner.runAsync("DeepSeekClientTests.v301OffCenterZoomCropSafetyGuardSuppressesUnsafeZoomAndAllowsCenteredZoom") {
            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)

            let offCenterZoomJSON = """
            {
              "defects": [],
              "subjectStatus": "clear",
              "detectedSubjectName": "白色空调",
              "detectedSubjectBox": { "x": 0.62, "y": 0.18, "w": 0.24, "h": 0.14 },
              "compositionScore": 84,
              "reasonShort": "切2倍拍空调",
              "sceneType": "indoor_room",
              "tip": "切2倍更干净",
              "guidance": {
                "direction": "zoomIn",
                "amount": "medium",
                "shortLabel": "切2倍更干净",
                "isAligned": false,
                "recommendedZoomFactor": 2.0
              },
              "hardware": { "mode": "autoWithBias", "zoomFactor": 2.0 }
            }
            """
            let (offCenterClient, offCenterHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: offCenterZoomJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: offCenterHost) }

            let wideTelemetry = CameraTelemetry(
                iso: 100,
                shutterSeconds: 1.0 / 120.0,
                aperture: 1.6,
                evBias: 0.0,
                exposureTargetOffset: 0.0,
                zoomFactor: 0.6,
                equivalentFocalLengthMM: 16,
                kelvin: 5200,
                tint: 0,
                focusLensPosition: 0.5,
                highlightClipPct: 1.0,
                shadowClipPct: 1.0,
                meanLuma: 0.5
            )
            let selection = UserSubjectSelection(
                name: "白色空调",
                normalizedBox: NormalizedRect(x: 0.62, y: 0.18, w: 0.24, h: 0.14),
                mode: .freehandLasso
            )
            let guarded = try await offCenterClient.analyzeViewfinder(
                imageData: img,
                telemetry: wideTelemetry,
                capabilities: .iPhone16Main,
                userIntent: nil,
                sessionContext: nil,
                isVerificationPass: false,
                selectedSubject: selection
            )
            try assertNil(guarded.hardware.zoomFactor)
            let gg = try assertNotNil(guarded.guidance)
            try assertTrue(gg.direction == .right || gg.direction == .tiltUp)
            try assertNil(gg.recommendedZoomFactor)
            try assertFalse(gg.isAligned)
            try assertEqual(guarded.reasonShort, "先把白色空调带进画面里")

            let centeredZoomJSON = """
            {
              "defects": ["四周边缘太乱"],
              "subjectStatus": "clear",
              "detectedSubjectName": "白色空调",
              "detectedSubjectBox": { "x": 0.40, "y": 0.40, "w": 0.20, "h": 0.20 },
              "compositionScore": 68,
              "reasonShort": "去掉边缘杂物",
              "sceneType": "indoor_room",
              "tip": "切2倍更干净",
              "guidance": {
                "direction": "zoomIn",
                "amount": "medium",
                "shortLabel": "切2倍更干净",
                "isAligned": false,
                "recommendedZoomFactor": 2.0
              },
              "hardware": { "mode": "autoWithBias", "zoomFactor": 2.0 }
            }
            """
            let (centeredClient, centeredHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: centeredZoomJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: centeredHost) }

            let preserved = try await centeredClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(preserved.hardware.zoomFactor, 2.0)
            try assertEqual(preserved.guidance?.direction, .zoomIn)
            try assertEqual(preserved.guidance?.recommendedZoomFactor, 2.0)

            let nilZoomBypassJSON = """
            {
              "defects": ["边缘太乱"],
              "subjectStatus": "clear",
              "detectedSubjectName": "白色空调",
              "detectedSubjectBox": { "x": 0.72, "y": 0.35, "w": 0.22, "h": 0.25 },
              "compositionScore": 65,
              "reasonShort": "拉近更干净",
              "sceneType": "indoor_room",
              "tip": "切2倍更干净",
              "guidance": {
                "direction": "zoomIn",
                "amount": "medium",
                "shortLabel": "切2倍更干净",
                "isAligned": false,
                "recommendedZoomFactor": null
              },
              "hardware": { "mode": "autoWithBias", "zoomFactor": null }
            }
            """
            let (nilZoomClient, nilZoomHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: nilZoomBypassJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: nilZoomHost) }

            let nilZoomGuarded = try await nilZoomClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertNil(nilZoomGuarded.hardware.zoomFactor)
            try assertEqual(nilZoomGuarded.guidance?.direction, .right)
            try assertNil(nilZoomGuarded.guidance?.recommendedZoomFactor)

            let snapBypassJSON = """
            {
              "defects": ["边缘有杂物"],
              "subjectStatus": "clear",
              "detectedSubjectName": "桌角咖啡",
              "detectedSubjectBox": { "x": 0.24, "y": 0.35, "w": 0.25, "h": 0.30 },
              "compositionScore": 66,
              "reasonShort": "切焦段更干净",
              "sceneType": "cafe",
              "tip": "切2倍更干净",
              "guidance": {
                "direction": "zoomIn",
                "amount": "medium",
                "shortLabel": "切2倍更干净",
                "isAligned": false,
                "recommendedZoomFactor": 1.5
              },
              "hardware": { "mode": "autoWithBias", "zoomFactor": 1.5 }
            }
            """
            let (snapClient, snapHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: snapBypassJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: snapHost) }

            let snapGuarded = try await snapClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertNil(snapGuarded.hardware.zoomFactor)
            try assertEqual(snapGuarded.guidance?.direction, .left)
            try assertNil(snapGuarded.guidance?.recommendedZoomFactor)
        }

        await runner.runAsync("DeepSeekClientTests.v301CandidateHintJargonSanitizationAndCameraSignPromptRules") {
            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)
            let jargonCandJSON = """
            {
              "defects": ["画面主角不明确"],
              "subjectStatus": "ambiguous",
              "subjectCandidates": [
                { "id": "chair", "name": "白椅", "box": { "x": 0.15, "y": 0.50, "w": 0.30, "h": 0.40 }, "hint": "居中构图更利落" },
                { "id": "desk",  "name": "木桌", "box": { "x": 0.45, "y": 0.55, "w": 0.30, "h": 0.35 }, "hint": "重心抬高更稳重" },
                { "id": "ac",    "name": "白色空调", "box": { "x": 0.62, "y": 0.18, "w": 0.24, "h": 0.14 }, "hint": "凑近拍更干净" }
              ],
              "compositionScore": 55,
              "reasonShort": "请点选你想拍的主角",
              "sceneType": "indoor_room",
              "tip": "",
              "guidance": null,
              "hardware": { "mode": "autoWithBias" }
            }
            """
            let (client, host, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: jargonCandJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let result = try await client.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(result.subjectCandidates.count, 3)
            try assertEqual(result.subjectCandidates[0].name, "白椅")
            try assertFalse(result.subjectCandidates[0].hint.contains("构图"))
            try assertEqual(result.subjectCandidates[0].hint, "")
            try assertEqual(result.subjectCandidates[1].name, "木桌")
            try assertFalse(result.subjectCandidates[1].hint.contains("重心"))
            try assertEqual(result.subjectCandidates[1].hint, "")
            try assertEqual(result.subjectCandidates[2].name, "白色空调")
            try assertEqual(result.subjectCandidates[2].hint, "凑近拍更干净")

            try assertTrue(PromptBuilder.directorSystemPrompt.contains("镜头移动方向正负铁律"))
            try assertTrue(PromptBuilder.directorSystemPrompt.contains("INTERNAL COMPOSITION GRAMMAR"))
            try assertTrue(PromptBuilder.directorSystemPrompt.contains("x ≈ 0.33"))
            try assertTrue(PromptBuilder.directorSystemPrompt.contains("x ≈ 0.67"))
            try assertTrue(PromptBuilder.containsBannedJargon("居中构图更利落"))
            try assertTrue(PromptBuilder.containsBannedJargon("重心抬高更稳重"))
            try assertTrue(PromptBuilder.containsBannedJargon("三分线更稳"))
        }
    }
}
