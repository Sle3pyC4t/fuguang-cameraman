import Foundation
import FuguangCore

public enum CoreCodecTestSuite {
    public static func runAll(_ runner: inout TestRunner) {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        runner.run("Core.ColorRecipeCodec.testDecodeSpecColorRecipeProtocolBAndRoundTrip") {
            let json = """
            {
              "styleName": "富士 Classic Chrome 蓝调",
              "explanation": "压低高光霓虹保留色彩层次，阴影微冷，主体面部单独提亮 0.25 档",
              "global": {
                "exposure": -0.1,
                "contrast": 1.08,
                "highlights": -0.45,
                "shadows": 0.30,
                "blacks": -0.05,
                "whites": 0.05,
                "temperatureDelta": -280,
                "tintDelta": 6,
                "vibrance": 0.15,
                "saturation": -0.05
              },
              "splitTone": {
                "shadowHue": 208,
                "shadowSaturation": 0.18,
                "highlightHue": 40,
                "highlightSaturation": 0.10,
                "balance": 0.0
              },
              "film": {
                "grainAmount": 0.16,
                "grainSize": 1.1,
                "halationAmount": 0.20,
                "vignetteIntensity": 0.28
              },
              "local": {
                "subjectExposure": 0.25,
                "subjectWarmth": 120,
                "backgroundExposure": -0.30,
                "backgroundBlurRadius": 6.0,
                "skyExposure": -0.35,
                "skySaturation": 0.20
              },
              "geometry": {
                "straightenDegrees": -1.4,
                "aspectRatio": "16:9",
                "cropCenterOffset": { "x": 0.0, "y": -0.04 },
                "cropScale": 0.92
              }
            }
            """
            let recipe = try decoder.decode(ColorRecipe.self, from: Data(json.utf8))
            try assertEqual(recipe.styleName, "富士 Classic Chrome 蓝调")
            try assertEqual(recipe.global.exposure, -0.1, accuracy: 1e-6)
            try assertEqual(recipe.global.contrast, 1.08, accuracy: 1e-6)
            try assertEqual(recipe.global.temperatureDelta, -280, accuracy: 1e-6)
            try assertEqual(recipe.splitTone.shadowHue, 208, accuracy: 1e-6)
            try assertEqual(recipe.film.halationAmount, 0.20, accuracy: 1e-6)
            try assertEqual(recipe.local.backgroundBlurRadius, 6.0, accuracy: 1e-6)
            try assertEqual(recipe.geometry.straightenDegrees, -1.4, accuracy: 1e-6)
            try assertEqual(recipe.geometry.aspectRatio, .ratio16x9)
            try assertEqual(recipe.geometry.cropCenterOffset, NormalizedPoint(x: 0.0, y: -0.04))
            try assertEqual(recipe.geometry.cropScale, 0.92, accuracy: 1e-6)
            try assertFalse(recipe.isIdentity)

            let encoded = try encoder.encode(recipe)
            let roundTripped = try decoder.decode(ColorRecipe.self, from: encoded)
            try assertEqual(roundTripped, recipe)
        }

        runner.run("Core.ColorRecipeCodec.testTolerantDecodingOfEmptyAndPartialColorRecipeJSON") {
            let emptyRecipe = try decoder.decode(ColorRecipe.self, from: Data("{}".utf8))
            try assertEqual(emptyRecipe, .identity)
            try assertTrue(emptyRecipe.isIdentity)

            let partialJSON = """
            {
              "styleName": "Soft Film",
              "global": {
                "exposure": "-0.35",
                "contrast": null,
                "shadows": 0.25
              },
              "splitTone": null,
              "film": { "grainAmount": 0.22 },
              "geometry": { "aspectRatio": "unknown_ratio", "cropScale": null }
            }
            """
            let partial = try decoder.decode(ColorRecipe.self, from: Data(partialJSON.utf8))
            try assertEqual(partial.styleName, "Soft Film")
            try assertEqual(partial.explanation, "")
            try assertEqual(partial.global.exposure, -0.35, accuracy: 1e-6)
            try assertEqual(partial.global.contrast, 1.0, accuracy: 1e-6)
            try assertEqual(partial.global.shadows, 0.25, accuracy: 1e-6)
            try assertEqual(partial.splitTone, .identity)
            try assertEqual(partial.film.grainAmount, 0.22, accuracy: 1e-6)
            try assertEqual(partial.film.grainSize, 1.0, accuracy: 1e-6)
            try assertEqual(partial.local, .identity)
            try assertEqual(partial.geometry.aspectRatio, .original)
            try assertEqual(partial.geometry.cropScale, 1.0, accuracy: 1e-6)

            let aliasRecipe = try decoder.decode(ColorRecipe.self, from: Data(#"{"geometry": {"aspectRatio": "16 x 9"}}"#.utf8))
            try assertEqual(aliasRecipe.geometry.aspectRatio, .ratio16x9)
            try assertEqual(aliasRecipe.geometry.aspectRatio.numericRatio ?? 0, 16.0 / 9.0, accuracy: 1e-6)
        }

        runner.run("Core.ColorRecipeCodec.testInvalidRootJSONThrowsDecodingError") {
            try assertThrows(try decoder.decode(ColorRecipe.self, from: Data("not-json".utf8)))
            try assertThrows(try decoder.decode(ColorRecipe.self, from: Data("[1, 2, 3]".utf8)))
        }

        runner.run("Core.ColorRecipeCodec.testExtremeAndNonFiniteColorRecipeValuesAreClamped") {
            let extreme = ColorRecipe(
                styleName: "   ",
                explanation: "Extreme test",
                global: GlobalAdjustments(
                    exposure: 99.0, contrast: -5.0, highlights: -10.0, shadows: 10.0,
                    blacks: -9.0, whites: 9.0, temperatureDelta: 50_000.0, tintDelta: -999.0,
                    vibrance: .nan, saturation: .infinity
                ),
                splitTone: SplitToneAdjustments(
                    shadowHue: -45.0, shadowSaturation: 5.0,
                    highlightHue: 720.0, highlightSaturation: -2.0, balance: 4.0
                ),
                film: FilmAdjustments(
                    grainAmount: 3.0, grainSize: 0.01, halationAmount: -1.0, vignetteIntensity: 8.0
                ),
                local: LocalAdjustments(
                    subjectExposure: 12.0, subjectWarmth: -9000.0, backgroundExposure: -20.0,
                    backgroundBlurRadius: 500.0, skyExposure: 15.0, skySaturation: -5.0
                ),
                geometry: GeometryAdjustments(
                    straightenDegrees: 180.0, aspectRatio: .ratio1x1,
                    cropCenterOffset: NormalizedPoint(x: 2.5, y: -3.0), cropScale: 0.02
                )
            )
            let clamped = extreme.clamped()
            try assertEqual(clamped.styleName, "Original")
            try assertEqual(clamped.global.exposure, 3.0)
            try assertEqual(clamped.global.contrast, 0.5)
            try assertEqual(clamped.global.highlights, -1.0)
            try assertEqual(clamped.global.shadows, 1.0)
            try assertEqual(clamped.global.blacks, -0.5)
            try assertEqual(clamped.global.whites, 0.5)
            try assertEqual(clamped.global.temperatureDelta, 3000.0)
            try assertEqual(clamped.global.tintDelta, -100.0)
            try assertEqual(clamped.global.vibrance, 0.0)
            try assertEqual(clamped.global.saturation, 0.0)
            try assertEqual(clamped.splitTone.shadowHue, 0.0)
            try assertEqual(clamped.splitTone.shadowSaturation, 1.0)
            try assertEqual(clamped.splitTone.highlightHue, 360.0)
            try assertEqual(clamped.splitTone.highlightSaturation, 0.0)
            try assertEqual(clamped.splitTone.balance, 1.0)
            try assertEqual(clamped.film.grainAmount, 1.0)
            try assertEqual(clamped.film.grainSize, 0.5)
            try assertEqual(clamped.film.halationAmount, 0.0)
            try assertEqual(clamped.film.vignetteIntensity, 1.0)
            try assertEqual(clamped.local.subjectExposure, 2.0)
            try assertEqual(clamped.local.subjectWarmth, -1500.0)
            try assertEqual(clamped.local.backgroundExposure, -2.5)
            try assertEqual(clamped.local.backgroundBlurRadius, 30.0)
            try assertEqual(clamped.local.skyExposure, 2.0)
            try assertEqual(clamped.local.skySaturation, -1.0)
            try assertEqual(clamped.geometry.straightenDegrees, 45.0)
            try assertEqual(clamped.geometry.aspectRatio, .ratio1x1)
            try assertEqual(clamped.geometry.cropCenterOffset, NormalizedPoint(x: 0.5, y: -0.5))
            try assertEqual(clamped.geometry.cropScale, 0.25)
        }

        runner.run("Core.DirectorDecisionCodec.testDecodeSpecDirectorDecisionProtocolA") {
            let json = """
            {
              "sceneType": "sunset_portrait",
              "compositionScore": 78,
              "tip": "向右移半步避开背景路灯，机位略低更显修长",
              "guideBox": { "x": 0.35, "y": 0.22, "w": 0.32, "h": 0.58 },
              "hardware": {
                "mode": "aperturePriority",
                "zoomFactor": 2.0,
                "evBias": -0.7,
                "targetAperture": 1.8,
                "targetShutterSeconds": null,
                "targetISO": null,
                "whiteBalanceKelvin": 6200,
                "whiteBalanceTint": 5,
                "focusPoint": { "x": 0.51, "y": 0.34 },
                "focusLensPosition": null
              },
              "suggestedPresetName": "日落暖金胶片",
              "livePreviewRecipe": null
            }
            """
            let decision = try decoder.decode(DirectorDecision.self, from: Data(json.utf8))
            try assertEqual(decision.sceneType, "sunset_portrait")
            try assertEqual(decision.compositionScore, 78)
            try assertEqual(decision.guideBox, GuideBox(x: 0.35, y: 0.22, w: 0.32, h: 0.58))
            try assertEqual(decision.hardware.mode, .aperturePriority)
            try assertEqual(decision.hardware.zoomFactor, 2.0)
            try assertEqual(decision.hardware.evBias, -0.7)
            try assertEqual(decision.hardware.targetAperture, 1.8)
            try assertNil(decision.hardware.targetShutterSeconds)
            try assertNil(decision.hardware.targetISO)
            try assertEqual(decision.hardware.whiteBalanceKelvin, 6200)
            try assertEqual(decision.hardware.whiteBalanceTint, 5)
            try assertEqual(decision.hardware.focusPoint, NormalizedPoint(x: 0.51, y: 0.34))
            try assertEqual(decision.suggestedPresetName, "日落暖金胶片")
            try assertNil(decision.livePreviewRecipe)
        }

        runner.run("Core.DirectorDecisionCodec.testTolerantDirectorDecisionDecodingAndClamping") {
            let partialJSON = """
            {
              "compositionScore": 142.6,
              "guideBox": { "x": 0.8, "y": 0.9, "width": 0.5, "height": 0.5 },
              "hardware": { "mode": "bogus_mode", "evBias": 15.0 }
            }
            """
            let decoded = try decoder.decode(DirectorDecision.self, from: Data(partialJSON.utf8)).clamped()
            try assertEqual(decoded.sceneType, "general")
            try assertEqual(decoded.compositionScore, 100)
            try assertEqual(decoded.hardware.mode, .autoWithBias)
            try assertEqual(decoded.hardware.evBias, 8.0)
            let box = try assertNotNil(decoded.guideBox)
            try assertEqual(box.x, 0.8, accuracy: 1e-6)
            try assertEqual(box.w, 0.2, accuracy: 1e-6)
            try assertEqual(box.y, 0.9, accuracy: 1e-6)
            try assertEqual(box.h, 0.1, accuracy: 1e-6)
        }

        runner.run("Core.BurstSelectionCodec.testDecodeAndValidateBurstSelectionResultProtocolC") {
            let json = """
            {
              "bestIndex": 2,
              "summary": "第 3 张眼神最自然、人物完全合焦，且背景行人最少",
              "rankings": [
                { "index": 2, "score": 92, "note": "主体清晰、表情放松、构图平衡" },
                { "index": 0, "score": 76, "note": "人物略微闭眼" },
                { "index": 1, "score": 71, "note": "手部轻微动态模糊" }
              ]
            }
            """
            let result = try decoder.decode(BurstSelectionResult.self, from: Data(json.utf8))
            try assertEqual(result.bestIndex, 2)
            try assertEqual(result.rankings.count, 3)
            try assertEqual(result.rankings[0].score, 92)

            let dirtyJSON = """
            {
              "bestIndex": 99,
              "summary": "Burst summary",
              "rankings": [
                { "index": 1, "score": 88, "note": "Sharp" },
                { "index": 0, "score": 120, "note": "Top" },
                { "index": 5, "score": 95, "note": "Ghost frame" }
              ]
            }
            """
            let validated = try decoder.decode(BurstSelectionResult.self, from: Data(dirtyJSON.utf8)).validated(shotCount: 3)
            try assertEqual(validated.rankings.count, 2)
            try assertEqual(validated.rankings[0].index, 0)
            try assertEqual(validated.rankings[0].score, 100)
            try assertEqual(validated.bestIndex, 0)
        }

        runner.run("Core.PresetModelsCodec.testPresetModelsAndCapabilitiesRoundTrip") {
            let presets = UserPresetDTO.builtInPresets
            try assertGreaterThanOrEqual(presets.count, 4)

            let project = PhotoProjectDTO(
                phAssetLocalID: "ASSET-LOCAL-ID-1234",
                telemetry: .neutral,
                currentRecipe: presets[1].recipe,
                recipeHistory: [.identity, presets[1].recipe],
                chatHistory: [
                    ChatTurnDTO(role: .user, text: "暗部再亮一点，颗粒减半"),
                    ChatTurnDTO(role: .assistant, text: "已为你微调暗部和颗粒", resultingRecipe: presets[1].recipe)
                ]
            )
            let encoded = try encoder.encode(project)
            let decoded = try decoder.decode(PhotoProjectDTO.self, from: encoded)
            try assertEqual(decoded.phAssetLocalID, "ASSET-LOCAL-ID-1234")
            try assertEqual(decoded.chatHistory.count, 2)
            try assertEqual(decoded.currentRecipe, presets[1].recipe)

            let minimalCapJSON = """
            {
              "deviceClass": "iPhone 18 Pro",
              "availableZoomFactors": [0.5, 1.0, 2.0, 4.0, 8.0],
              "minISO": 25,
              "maxISO": 6400,
              "minShutterSeconds": 0.0000125,
              "maxShutterSeconds": 1.0,
              "supportsVariableAperture": true,
              "supportedApertureStops": [1.48, 1.8, 2.8, 4.0],
              "fixedAperture": 1.48,
              "supportsProRAW": true
            }
            """
            let cap = try decoder.decode(CameraCapabilityProfile.self, from: Data(minimalCapJSON.utf8))
            try assertTrue(cap.supportsVariableAperture)
            try assertEqual(cap.supportedApertureStops, [1.48, 1.8, 2.8, 4.0])
            try assertEqual(cap.minExposureTargetBias, -8.0)
            try assertEqual(cap.maxWhiteBalanceGain, 4.0)
        }

        runner.run("Core.SpatialGuidanceCodec.testDecodingClampingAndLegacyFallback") {
            let v2JSON = """
            {
              "sceneType": "portrait",
              "compositionScore": 64,
              "hardware": { "mode": "autoWithBias", "evBias": -0.3 },
              "guidance": {
                "direction": "left",
                "amount": "medium",
                "currentSubjectPoint": { "x": 0.62, "y": 0.48 },
                "targetPoint": { "x": 0.50, "y": 0.45 },
                "pitchDeltaDegrees": 3.5,
                "rollDeltaDegrees": -1.2,
                "yawDeltaDegrees": -6.0,
                "shortLabel": "往左移",
                "isAligned": false
              }
            }
            """
            let decision = try decoder.decode(DirectorDecision.self, from: Data(v2JSON.utf8))
            let guidance = try assertNotNil(decision.guidance)
            try assertEqual(guidance.direction, .left)
            try assertEqual(guidance.amount, .medium)
            try assertEqual(guidance.currentSubjectPoint, NormalizedPoint(x: 0.62, y: 0.48))
            try assertEqual(guidance.targetPoint, NormalizedPoint(x: 0.50, y: 0.45))
            try assertEqual(guidance.pitchDeltaDegrees, 3.5, accuracy: 1e-6)
            try assertEqual(guidance.rollDeltaDegrees, -1.2, accuracy: 1e-6)
            try assertEqual(guidance.yawDeltaDegrees, -6.0, accuracy: 1e-6)
            try assertEqual(guidance.shortLabel, "往左移")
            try assertFalse(guidance.isAligned)
            try assertEqual(decision.tip, "往左移")

            let extremeGuidance = SpatialGuidance(
                direction: .tiltUp,
                amount: .large,
                currentSubjectPoint: NormalizedPoint(x: -0.5, y: 1.8),
                targetPoint: NormalizedPoint(x: 2.0, y: -1.0),
                pitchDeltaDegrees: 75.0,
                rollDeltaDegrees: -90.0,
                yawDeltaDegrees: .nan,
                shortLabel: "   ",
                isAligned: false
            ).clamped()
            try assertEqual(extremeGuidance.currentSubjectPoint, NormalizedPoint(x: 0.0, y: 1.0))
            try assertEqual(extremeGuidance.targetPoint, NormalizedPoint(x: 1.0, y: 0.0))
            try assertEqual(extremeGuidance.pitchDeltaDegrees, 30.0, accuracy: 1e-6)
            try assertEqual(extremeGuidance.rollDeltaDegrees, -30.0, accuracy: 1e-6)
            try assertEqual(extremeGuidance.yawDeltaDegrees, 0.0, accuracy: 1e-6)
            try assertEqual(extremeGuidance.shortLabel, "抬高镜头")

            for dir in MoveDirection.allCases {
                try assertFalse(dir.defaultShortLabel.isEmpty)
                try assertLessThanOrEqual(dir.defaultShortLabel.count, 6)
            }
            try assertEqual(MoveDirection.zoomIn.defaultShortLabel, "切2倍更干净")
            try assertEqual(MoveDirection.zoomOut.defaultShortLabel, "换广角")
            try assertEqual(MoveDirection.zoomIn.formattedShortLabel(recommendedZoomFactor: 4.0), "切4倍更干净")
            try assertEqual(MoveDirection.zoomIn.formattedShortLabel(recommendedZoomFactor: 2.0), "切2倍更干净")
            try assertEqual(MoveDirection.zoomIn.formattedShortLabel(recommendedZoomFactor: nil), "切2倍更干净")
            try assertEqual(MoveDirection.zoomOut.formattedShortLabel(recommendedZoomFactor: 0.5), "切0.5倍广角")
            try assertEqual(MoveDirection.zoomOut.formattedShortLabel(recommendedZoomFactor: 1.0), "切1倍")
            try assertEqual(MoveDirection.zoomOut.formattedShortLabel(recommendedZoomFactor: nil), "换广角")
            try assertEqual(MoveDirection.left.formattedShortLabel(recommendedZoomFactor: 2.0), "往左移")

            let legacyAligned = try decoder.decode(
                DirectorDecision.self,
                from: Data(#"{"sceneType":"street","compositionScore":88,"tip":"不错"}"#.utf8)
            )
            try assertEqual(legacyAligned.guidance, .aligned)
            try assertEqual(legacyAligned.guidance?.isAligned, true)
            try assertEqual(legacyAligned.guidance?.shortLabel, "完美")

            let legacyBelow88 = try decoder.decode(
                DirectorDecision.self,
                from: Data(#"{"sceneType":"street","compositionScore":87,"tip":"不错"}"#.utf8)
            )
            try assertNil(legacyBelow88.guidance)

            let legacyWithDefects = try decoder.decode(
                DirectorDecision.self,
                from: Data(#"{"sceneType":"street","compositionScore":95,"defects":["左侧有窗框遮挡"],"reasonShort":"避开左侧窗框"}"#.utf8)
            )
            try assertEqual(legacyWithDefects.defects, ["左侧有窗框遮挡"])
            try assertEqual(legacyWithDefects.reasonShort, "避开左侧窗框")
            try assertNil(legacyWithDefects.guidance)

            let zoomJSON = """
            {
              "defects": ["边缘有窗框杂物"],
              "reasonShort": "切2倍画面更干净",
              "compositionScore": 62,
              "guidance": {
                "direction": "zoomIn",
                "amount": "medium",
                "recommendedZoomFactor": 2.0,
                "shortLabel": "切2倍更干净",
                "isAligned": false
              }
            }
            """
            let zoomDecision = try decoder.decode(DirectorDecision.self, from: Data(zoomJSON.utf8)).clamped()
            try assertEqual(zoomDecision.defects, ["边缘有窗框杂物"])
            try assertEqual(zoomDecision.reasonShort, "切2倍画面更干净")
            try assertEqual(zoomDecision.guidance?.direction, .zoomIn)
            try assertEqual(zoomDecision.guidance?.recommendedZoomFactor, 2.0)

            let clampedZoom = SpatialGuidance(direction: .zoomIn, recommendedZoomFactor: 50.0).clamped()
            try assertEqual(clampedZoom.recommendedZoomFactor, 10.0)
        }

        runner.run("Core.ColorRecipe.testInterpolatedAndIgnoringGeometry") {
            let styled = ColorRecipe(
                styleName: "复古胶片",
                explanation: "测试配方",
                global: GlobalAdjustments(
                    exposure: -0.4,
                    contrast: 1.20,
                    highlights: -0.50,
                    shadows: 0.40,
                    blacks: -0.10,
                    whites: 0.10,
                    temperatureDelta: 400,
                    tintDelta: 10,
                    vibrance: 0.20,
                    saturation: -0.20
                ),
                splitTone: SplitToneAdjustments(
                    shadowHue: 208,
                    shadowSaturation: 0.20,
                    highlightHue: 40,
                    highlightSaturation: 0.10,
                    balance: 0.20
                ),
                film: FilmAdjustments(
                    grainAmount: 0.20,
                    grainSize: 1.40,
                    halationAmount: 0.30,
                    vignetteIntensity: 0.40,
                    lutID: "cinestill_800t",
                    lutIntensity: 0.90
                ),
                local: LocalAdjustments(
                    subjectExposure: 0.40,
                    subjectWarmth: 200,
                    backgroundExposure: -0.40,
                    backgroundBlurRadius: 10.0,
                    skyExposure: -0.50,
                    skySaturation: 0.30
                ),
                geometry: GeometryAdjustments(
                    straightenDegrees: -2.0,
                    aspectRatio: .ratio16x9,
                    cropCenterOffset: NormalizedPoint(x: 0.05, y: -0.05),
                    cropScale: 0.90
                )
            )

            try assertEqual(styled.interpolated(strength: 0.0), .identity)
            try assertEqual(styled.interpolated(strength: -0.5), .identity)
            try assertEqual(styled.interpolated(strength: .nan), .identity)
            try assertEqual(styled.interpolated(strength: 1.0), styled)
            try assertEqual(styled.interpolated(strength: 2.5), styled)

            let half = styled.interpolated(strength: 0.5)
            try assertEqual(half.styleName, "复古胶片")
            try assertEqual(half.global.exposure, -0.2, accuracy: 1e-9)
            try assertEqual(half.global.contrast, 1.10, accuracy: 1e-9)
            try assertEqual(half.global.temperatureDelta, 200, accuracy: 1e-9)
            try assertEqual(half.global.saturation, -0.10, accuracy: 1e-9)
            try assertEqual(half.splitTone.shadowHue, 208, accuracy: 1e-9)
            try assertEqual(half.splitTone.shadowSaturation, 0.10, accuracy: 1e-9)
            try assertEqual(half.splitTone.highlightHue, 40, accuracy: 1e-9)
            try assertEqual(half.splitTone.highlightSaturation, 0.05, accuracy: 1e-9)
            try assertEqual(half.splitTone.balance, 0.10, accuracy: 1e-9)
            try assertEqual(half.film.grainAmount, 0.10, accuracy: 1e-9)
            try assertEqual(half.film.grainSize, 1.20, accuracy: 1e-9)
            try assertEqual(half.film.halationAmount, 0.15, accuracy: 1e-9)
            try assertEqual(half.film.vignetteIntensity, 0.20, accuracy: 1e-9)
            try assertEqual(half.film.lutID, "cinestill_800t")
            try assertEqual(half.film.lutIntensity, 0.45, accuracy: 1e-9)
            try assertEqual(half.local.subjectExposure, 0.20, accuracy: 1e-9)
            try assertEqual(half.local.backgroundBlurRadius, 5.0, accuracy: 1e-9)
            try assertEqual(half.geometry, styled.geometry)

            let zeroLUTRecipe = ColorRecipe(film: FilmAdjustments(lutID: "fuji_classic_chrome", lutIntensity: 0.0))
            try assertTrue(zeroLUTRecipe.film.isIdentity)
            try assertTrue(zeroLUTRecipe.isIdentity)
            try assertNil(styled.interpolated(strength: 0.0).film.lutID)

            let noGeo = styled.ignoringGeometry()
            try assertEqual(noGeo.geometry, .identity)
            try assertEqual(noGeo.global, styled.global)
            try assertEqual(noGeo.splitTone, styled.splitTone)
            try assertEqual(noGeo.film, styled.film)
            try assertEqual(noGeo.local, styled.local)
            try assertEqual(noGeo.styleName, styled.styleName)
        }

        runner.run("Core.PresetModels.testBuiltInPresetsOrderingTimestampsAndSafety") {
            let presets = UserPresetDTO.builtInPresets
            try assertEqual(presets.count, 6)
            try assertEqual(
                presets.map(\.name),
                ["原图", "富士经典", "柯达暖调", "理光街头", "港风青橙", "徕卡黑白"]
            )
            try assertEqual(
                presets.map { $0.recipe.film.lutID },
                [nil, "fuji_classic_chrome", "kodak_portra_400", "ricoh_positive", "cinestill_800t", "leica_monochrom"]
            )
            try assertEqual(presets[0].id, UserPresetDTO.originalPresetID)
            try assertEqual(presets[0].recipe, .identity)
            try assertTrue(presets[0].recipe.isIdentity)
            try assertEqual(presets[2].recipe.film.halationAmount, 0.10, accuracy: 1e-6)
            try assertEqual(presets[4].recipe.film.halationAmount, 0.24, accuracy: 1e-6)
            try assertEqual(presets[5].recipe.film.lutIntensity, 1.0, accuracy: 1e-6)
            for lutPreset in presets.dropFirst() {
                try assertEqual(lutPreset.recipe.global.contrast, 1.0, accuracy: 1e-6)
                try assertEqual(lutPreset.recipe.global.blacks, 0.0, accuracy: 1e-6)
                try assertEqual(lutPreset.recipe.global.whites, 0.0, accuracy: 1e-6)
                try assertTrue((-0.06...0.0).contains(lutPreset.recipe.global.highlights))
                try assertLessThanOrEqual(lutPreset.recipe.film.vignetteIntensity, 0.14)
                try assertTrue((0.08...0.16).contains(lutPreset.recipe.film.grainAmount))
            }
            try assertEqual(Set(presets.map(\.id)).count, 6)
            for i in 1..<presets.count {
                try assertLessThan(presets[i - 1].createdAt, presets[i].createdAt)
            }
            let sortedByDate = presets.sorted { $0.createdAt < $1.createdAt }
            try assertEqual(sortedByDate.map(\.id), presets.map(\.id))

            for preset in presets {
                try assertTrue(preset.isPinnedToViewfinder)
                try assertEqual(preset.recipe.geometry, .identity)
                try assertEqual(preset.recipe, preset.recipe.clamped())
            }
        }

        runner.run("Core.SubjectModels.testCandidatesSelectionAndAmbiguousCodec") {
            let ambiguousJSON = """
            {
              "sceneType": "cluttered_street",
              "subjectStatus": "ambiguous",
              "detectedSubjectName": null,
              "detectedSubjectBox": null,
              "subjectCandidates": [
                { "id": "bridge", "name": "蓝色天桥", "box": { "x": 0.1, "y": 0.2, "w": 0.7, "h": 0.25 }, "hint": "横跨画面更大气" },
                { "name": "红色巴士", "box": { "x": 0.6, "y": 0.55, "w": 0.6, "h": 0.5 }, "hint": "切2倍更有港味" },
                { "id": "empty_skip", "name": "   ", "box": { "x": 0.0, "y": 0.0, "w": 0.1, "h": 0.1 }, "hint": "ignored" },
                { "id": "sign", "name": "街角招牌", "box": { "x": 0.05, "y": 0.1, "w": 0.2, "h": 0.3 }, "hint": "拍局部细节" },
                { "id": "fourth", "name": "第四个候选", "box": { "x": 0.4, "y": 0.4, "w": 0.2, "h": 0.2 }, "hint": "应被截断" }
              ],
              "defects": [],
              "compositionScore": 92,
              "reasonShort": "请点选你想拍的主角"
            }
            """
            let decision = try decoder.decode(DirectorDecision.self, from: Data(ambiguousJSON.utf8)).clamped()
            try assertEqual(decision.subjectStatus, .ambiguous)
            try assertNil(decision.detectedSubjectName)
            try assertNil(decision.detectedSubjectBox)
            try assertNil(decision.guidance)
            try assertEqual(decision.subjectCandidates.count, 3)
            try assertEqual(decision.subjectCandidates.map(\.name), ["蓝色天桥", "红色巴士", "街角招牌"])
            try assertFalse(decision.subjectCandidates[1].id.isEmpty)
            try assertEqual(decision.subjectCandidates[1].box.w, 0.4, accuracy: 1e-6)
            try assertEqual(decision.subjectCandidates[1].box.h, 0.45, accuracy: 1e-6)

            let clearJSON = """
            {
              "sceneType": "cafe",
              "subjectStatus": "clear",
              "detectedSubjectName": "桌角咖啡",
              "detectedSubjectBox": { "x": 0.3, "y": 0.4, "w": 0.25, "h": 0.3 },
              "subjectCandidates": [],
              "compositionScore": 90,
              "defects": [],
              "reasonShort": "杯口干净，正好拍"
            }
            """
            let clearDecision = try decoder.decode(DirectorDecision.self, from: Data(clearJSON.utf8))
            try assertEqual(clearDecision.subjectStatus, .clear)
            try assertEqual(clearDecision.detectedSubjectName, "桌角咖啡")
            try assertEqual(clearDecision.detectedSubjectBox, NormalizedRect(x: 0.3, y: 0.4, w: 0.25, h: 0.3))
            try assertEqual(clearDecision.guidance, .aligned)

            let selection = UserSubjectSelection(
                name: "  蓝色天桥  ",
                normalizedBox: NormalizedRect(x: -0.2, y: 0.8, w: 0.5, h: 0.5),
                normalizedPoint: NormalizedPoint(x: 1.5, y: -0.1),
                mode: .freehandLasso
            ).clamped()
            try assertEqual(selection.name, "蓝色天桥")
            try assertEqual(selection.normalizedBox.x, 0.0, accuracy: 1e-9)
            try assertEqual(selection.normalizedBox.y, 0.8, accuracy: 1e-9)
            try assertEqual(selection.normalizedBox.w, 0.5, accuracy: 1e-9)
            try assertEqual(selection.normalizedBox.h, 0.2, accuracy: 1e-9)
            try assertEqual(selection.normalizedPoint, NormalizedPoint(x: 1.0, y: 0.0))
            try assertEqual(selection.mode, .freehandLasso)

            let encodedSelection = try encoder.encode(selection)
            let decodedSelection = try decoder.decode(UserSubjectSelection.self, from: encodedSelection)
            try assertEqual(decodedSelection, selection)
        }

        runner.run("Core.V30Models.testOpticalIntentResilientDecodingAndLabels") {
            struct Wrapper: Codable {
                var intent: OpticalIntent?
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    self.intent = try? c.decodeIfPresent(OpticalIntent.self, forKey: .intent)
                }
                enum CodingKeys: String, CodingKey { case intent }
            }

            try assertEqual(OpticalIntent.bokeh.displayLabel, "奶油虚化")
            try assertEqual(OpticalIntent.starburst.displayLabel, "光学星芒")
            try assertEqual(OpticalIntent.edgeToEdgeSharp.displayLabel, "全景清晰")
            try assertEqual(OpticalIntent.freezeMotion.displayLabel, "凝结瞬间")

            let cases: [(String, OpticalIntent?)] = [
                (#"{"intent":"bokeh"}"#, .bokeh),
                (#"{"intent":"STARBURST"}"#, .starburst),
                (#"{"intent":"edge_to_edge_sharp"}"#, .edgeToEdgeSharp),
                (#"{"intent":"freeze-motion"}"#, .freezeMotion),
                (#"{"intent":"unknown_optical_mode"}"#, nil),
                (#"{"intent":null}"#, nil)
            ]
            for (json, expected) in cases {
                let decoded = try decoder.decode(Wrapper.self, from: Data(json.utf8))
                try assertEqual(decoded.intent, expected)
            }

            let cmd = try decoder.decode(
                HardwareControlCommand.self,
                from: Data(#"{"mode":"autoWithBias","opticalIntent":"edge_to_edge_sharp"}"#.utf8)
            )
            try assertEqual(cmd.opticalIntent, .edgeToEdgeSharp)

            let unknownCmd = try decoder.decode(
                HardwareControlCommand.self,
                from: Data(#"{"mode":"autoWithBias","opticalIntent":"laser_beam"}"#.utf8)
            )
            try assertNil(unknownCmd.opticalIntent)
        }

        runner.run("Core.V30Models.testCinemaLookDirectiveCodecClampingAndToColorRecipe") {
            let json = """
            {
              "lutID": "cinestill_800t",
              "lutIntensity": 1.4,
              "halation": 0.9,
              "grain": 0.8,
              "exposureDelta": -2.5,
              "contrast": 1.9,
              "highlightsDelta": -0.95,
              "shadowsDelta": 0.8,
              "temperatureDelta": 3000,
              "tintDelta": -90,
              "vibrance": 0.9,
              "vignette": 0.8,
              "moodCaption": "这是一个超过十六个字的超长电影感氛围描述文案测试"
            }
            """
            let clamped = try decoder.decode(CinemaLookDirective.self, from: Data(json.utf8)).clamped()
            try assertEqual(clamped.lutID, "cinestill_800t")
            try assertEqual(clamped.lutIntensity, 1.0, accuracy: 1e-6)
            try assertEqual(clamped.halation, 0.65, accuracy: 1e-6)
            try assertEqual(clamped.grain, 0.35, accuracy: 1e-6)
            try assertEqual(clamped.exposureDelta, -1.2, accuracy: 1e-6)
            try assertEqual(clamped.contrast, 1.30, accuracy: 1e-6)
            try assertEqual(clamped.highlightsDelta, -0.65, accuracy: 1e-6)
            try assertEqual(clamped.shadowsDelta, 0.45, accuracy: 1e-6)
            try assertEqual(clamped.temperatureDelta, 1200.0, accuracy: 1e-6)
            try assertEqual(clamped.tintDelta, -35.0, accuracy: 1e-6)
            try assertEqual(clamped.vibrance, 0.35, accuracy: 1e-6)
            try assertEqual(clamped.vignette, 0.45, accuracy: 1e-6)
            try assertEqual(clamped.moodCaption.count, 16)

            let recipe = clamped.toColorRecipe()
            try assertEqual(recipe.styleName, clamped.moodCaption)
            try assertEqual(recipe.film.lutID, "cinestill_800t")
            try assertEqual(recipe.film.lutIntensity, 1.0, accuracy: 1e-6)
            try assertEqual(recipe.film.halationAmount, 0.65, accuracy: 1e-6)
            try assertEqual(recipe.film.grainAmount, 0.35, accuracy: 1e-6)
            try assertEqual(recipe.film.vignetteIntensity, 0.45, accuracy: 1e-6)
            try assertEqual(recipe.global.exposure, -1.2, accuracy: 1e-6)
            try assertEqual(recipe.global.contrast, 1.30, accuracy: 1e-6)

            let noLUT = CinemaLookDirective(lutID: "  ", lutIntensity: 0.7, moodCaption: "素净日光").toColorRecipe()
            try assertNil(noLUT.film.lutID)
            try assertEqual(noLUT.styleName, "素净日光")
        }

        runner.run("Core.V30Models.testHiddenFrameSuggestionZoomSnapAndRejection") {
            let zooms = [0.5, 1.0, 2.0, 4.0, 8.0]
            let validJSON = """
            {
              "box": { "x": 0.20, "y": 0.30, "w": 0.55, "h": 0.25 },
              "recommendedZoom": 3.2,
              "recommendedAspect": "2.39:1",
              "tag": "四倍超长电影画幅标签超限",
              "reasonShort": "夕阳斜照在窗框上形成超长电影构图说明"
            }
            """
            let decoded = try decoder.decode(HiddenFrameSuggestion.self, from: Data(validJSON.utf8))
            let snapped = try assertNotNil(decoded.clamped(availableZoomFactors: zooms))
            try assertEqual(snapped.recommendedZoom, 4.0, accuracy: 1e-6)
            try assertEqual(snapped.recommendedAspect, .ratio239x100)
            try assertEqual(snapped.tag.count, 12)
            try assertEqual(snapped.reasonShort.count, 14)

            let wideCinema = HiddenFrameSuggestion(
                box: NormalizedRect(x: 0.02, y: 0.30, w: 0.95, h: 0.40),
                recommendedZoom: 1.0,
                recommendedAspect: .ratio239x100,
                tag: "2.39电影宽银幕",
                reasonShort: "裁掉杂乱天与地"
            )
            _ = try assertNotNil(wideCinema.clamped(availableZoomFactors: zooms))

            let tinyBox = HiddenFrameSuggestion(box: NormalizedRect(x: 0.4, y: 0.4, w: 0.12, h: 0.30), recommendedZoom: 4.0)
            try assertNil(tinyBox.clamped(availableZoomFactors: zooms))

            let flatBox = HiddenFrameSuggestion(box: NormalizedRect(x: 0.2, y: 0.4, w: 0.50, h: 0.10), recommendedZoom: 2.0)
            try assertNil(flatBox.clamped(availableZoomFactors: zooms))

            let fullBox = HiddenFrameSuggestion(box: NormalizedRect(x: 0.02, y: 0.02, w: 0.95, h: 0.95), recommendedZoom: 1.0)
            try assertNil(fullBox.clamped(availableZoomFactors: zooms))
            try assertNil(decoded.clamped(availableZoomFactors: []))

            let v3DecisionJSON = """
            {
              "sceneType": "night_street",
              "compositionScore": 84,
              "hardware": { "mode": "autoWithBias", "opticalIntent": "starburst" },
              "cinemaLook": { "lutID": "cinestill_800t", "lutIntensity": 0.85, "halation": 0.32, "moodCaption": "雨夜青橙 · 压光留霓虹" },
              "hiddenFrame": { "box": { "x": 0.3, "y": 0.25, "w": 0.4, "h": 0.35 }, "recommendedZoom": 2.0, "recommendedAspect": "16:9", "tag": "2× 霓虹切片", "reasonShort": "避开地面积水杂光" }
            }
            """
            let v3Decision = try decoder.decode(DirectorDecision.self, from: Data(v3DecisionJSON.utf8)).clamped()
            try assertEqual(v3Decision.hardware.opticalIntent, .starburst)
            try assertEqual(v3Decision.cinemaLook?.lutID, "cinestill_800t")
            try assertEqual(v3Decision.cinemaLook?.moodCaption, "雨夜青橙 · 压光留霓虹")
            try assertEqual(v3Decision.hiddenFrame?.recommendedAspect, .ratio16x9)
            try assertEqual(v3Decision.hiddenFrame?.recommendedZoom, 2.0)
        }

        runner.run("Core.V30Models.testMasterContactSheetFilmDNAAndPresetDNARoundTrip") {
            let sheetJSON = """
            {
              "curatorNote": "三版分别呈现日光纪实、电影宽银幕与银盐黑白",
              "variants": [
                {
                  "id": "v1",
                  "title": "境一 · 午后胶片",
                  "subtitle": "柔和暖光留白",
                  "aspectBadge": "",
                  "recipe": {
                    "styleName": "午后胶片",
                    "film": { "lutID": "kodak_portra_400", "lutIntensity": 0.9 },
                    "geometry": { "aspectRatio": "3:2" }
                  }
                },
                {
                  "title": "",
                  "subtitle": "雨夜霓虹",
                  "aspectBadge": "2.39:1",
                  "recipe": {
                    "styleName": "夜色青橙",
                    "global": { "exposure": 99.0 },
                    "geometry": { "aspectRatio": "2.39:1" }
                  }
                }
              ]
            }
            """
            let sheet = try decoder.decode(MasterContactSheetResult.self, from: Data(sheetJSON.utf8)).clamped()
            try assertEqual(sheet.variants.count, 2)
            try assertEqual(sheet.variants[0].id, "v1")
            try assertEqual(sheet.variants[0].aspectBadge, "3:2")
            try assertEqual(sheet.variants[1].title, "夜色青橙")
            try assertEqual(sheet.variants[1].recipe.global.exposure, 3.0, accuracy: 1e-6)
            try assertFalse(sheet.variants[1].id.isEmpty)

            let dnaJSON = """
            {
              "id": "conv800",
              "name": "深宵便利店800T超过十四个字会被截断",
              "usageNote": "适合夜晚霓虹街景与雨后反光路面超过二十四个字截断测试",
              "swatches": [{ "r": 1.5, "g": -0.2, "b": 0.4 }],
              "redBand": { "hueShiftDegrees": 80, "saturationDelta": 2.0, "luminanceDelta": -1.0 },
              "skinProtection": 1.8,
              "contrast": 2.5,
              "pivot": 0.1,
              "toeLift": 0.5,
              "shoulderRoll": 0.9,
              "isMonochrome": true,
              "monochromeWeights": { "r": 0.6, "g": 0.6, "b": 0.0 },
              "shadowTintHue": 420,
              "shadowTintSat": 0.9,
              "highlightTintHue": -30,
              "highlightTintSat": 0.8,
              "halation": 0.95,
              "grain": 0.7,
              "vignette": 0.9,
              "preferredEVBias": -2.5,
              "preferredOpticalIntent": "starburst"
            }
            """
            let dna = try decoder.decode(FilmDNARecipe.self, from: Data(dnaJSON.utf8)).clamped()
            try assertEqual(dna.id, "conv800")
            try assertEqual(dna.lutID, "dna_conv800")
            try assertEqual(dna.name.count, 14)
            try assertEqual(dna.usageNote.count, 24)
            try assertEqual(dna.swatches.count, 3)
            try assertEqual(dna.swatches[0], FilmDNASwatch(r: 1.0, g: 0.0, b: 0.4))
            try assertEqual(dna.redBand.hueShiftDegrees, 35.0, accuracy: 1e-6)
            try assertEqual(dna.redBand.saturationDelta, 0.65, accuracy: 1e-6)
            try assertEqual(dna.redBand.luminanceDelta, -0.35, accuracy: 1e-6)
            try assertEqual(dna.skinProtection, 1.0, accuracy: 1e-6)
            try assertEqual(dna.contrast, 1.45, accuracy: 1e-6)
            try assertEqual(dna.pivot, 0.25, accuracy: 1e-6)
            try assertEqual(dna.toeLift, 0.10, accuracy: 1e-6)
            try assertEqual(dna.shoulderRoll, 0.35, accuracy: 1e-6)
            try assertTrue(dna.isMonochrome)
            let weightSum = dna.monochromeWeights.r + dna.monochromeWeights.g + dna.monochromeWeights.b
            try assertEqual(weightSum, 1.0, accuracy: 1e-6)
            try assertEqual(dna.monochromeWeights.r, 0.5, accuracy: 1e-6)
            try assertEqual(dna.monochromeWeights.g, 0.5, accuracy: 1e-6)
            try assertEqual(dna.shadowTintHue, 360.0, accuracy: 1e-6)
            try assertEqual(dna.shadowTintSat, 0.45, accuracy: 1e-6)
            try assertEqual(dna.highlightTintHue, 0.0, accuracy: 1e-6)
            try assertEqual(dna.highlightTintSat, 0.45, accuracy: 1e-6)
            try assertEqual(dna.halation, 0.60, accuracy: 1e-6)
            try assertEqual(dna.grain, 0.35, accuracy: 1e-6)
            try assertEqual(dna.vignette, 0.40, accuracy: 1e-6)
            try assertEqual(dna.preferredEVBias, -1.2, accuracy: 1e-6)
            try assertEqual(dna.preferredOpticalIntent, .starburst)
            try assertEqual(FilmDNASwatch(r: 0, g: 0, b: 0).normalizedWeights(), .defaultMonochromeWeights)

            let monoRecipe = dna.toColorRecipe()
            try assertEqual(monoRecipe.film.lutID, "dna_conv800")
            try assertEqual(monoRecipe.film.lutIntensity, 1.0, accuracy: 1e-6)
            try assertEqual(monoRecipe.film.halationAmount, 0.0, accuracy: 1e-6)
            try assertEqual(monoRecipe.film.grainAmount, 0.35, accuracy: 1e-6)
            try assertEqual(monoRecipe.film.vignetteIntensity, 0.40, accuracy: 1e-6)
            try assertEqual(monoRecipe.global, .identity)

            var colorDNA = dna
            colorDNA.isMonochrome = false
            let colorRecipe = colorDNA.toColorRecipe()
            try assertEqual(colorRecipe.film.lutID, "dna_conv800")
            try assertEqual(colorRecipe.film.lutIntensity, 0.92, accuracy: 1e-6)
            try assertEqual(colorRecipe.film.halationAmount, 0.60, accuracy: 1e-6)
            try assertEqual(colorRecipe.film.grainAmount, 0.35, accuracy: 1e-6)
            try assertEqual(colorRecipe.film.vignetteIntensity, 0.40, accuracy: 1e-6)
            try assertEqual(colorRecipe.global, .identity)

            let dnaPreset = UserPresetDTO(name: dna.name, recipe: monoRecipe, isPinnedToViewfinder: true, filmDNA: dna)
            let encodedPreset = try encoder.encode(dnaPreset)
            let decodedPreset = try decoder.decode(UserPresetDTO.self, from: encodedPreset)
            try assertEqual(decodedPreset.filmDNA, dna)
            try assertEqual(decodedPreset.recipe.film.lutID, "dna_conv800")
        }

        runner.run("Core.ColorRecipe.testInterpolatedToOtherSmoothLUTTransitions") {
            let recipeA = ColorRecipe(
                styleName: "日落暖金",
                global: GlobalAdjustments(exposure: 0.4, contrast: 1.20, temperatureDelta: 400),
                splitTone: SplitToneAdjustments(shadowHue: 350, shadowSaturation: 0.20, highlightHue: 30, highlightSaturation: 0.10, balance: -0.2),
                film: FilmAdjustments(grainAmount: 0.20, grainSize: 1.20, halationAmount: 0.40, vignetteIntensity: 0.30, lutID: "kodak_portra_400", lutIntensity: 0.80)
            )
            let recipeB = ColorRecipe(
                styleName: "夜色青橙",
                global: GlobalAdjustments(exposure: -0.4, contrast: 1.00, temperatureDelta: -400),
                splitTone: SplitToneAdjustments(shadowHue: 10, shadowSaturation: 0.40, highlightHue: 210, highlightSaturation: 0.20, balance: 0.4),
                film: FilmAdjustments(grainAmount: 0.10, grainSize: 1.00, halationAmount: 0.10, vignetteIntensity: 0.10, lutID: "cinestill_800t", lutIntensity: 1.00)
            )

            let n0 = ColorRecipe.identity.interpolated(to: recipeA, t: 0.0)
            let n25 = ColorRecipe.identity.interpolated(to: recipeA, t: 0.25)
            let n50 = ColorRecipe.identity.interpolated(to: recipeA, t: 0.50)
            let n75 = ColorRecipe.identity.interpolated(to: recipeA, t: 0.75)
            let n100 = ColorRecipe.identity.interpolated(to: recipeA, t: 1.0)
            try assertEqual(n0, .identity)
            try assertEqual(n25.film.lutID, "kodak_portra_400")
            try assertEqual(n25.film.lutIntensity, 0.20, accuracy: 1e-6)
            try assertEqual(n50.film.lutID, "kodak_portra_400")
            try assertEqual(n50.film.lutIntensity, 0.40, accuracy: 1e-6)
            try assertEqual(n75.film.lutID, "kodak_portra_400")
            try assertEqual(n75.film.lutIntensity, 0.60, accuracy: 1e-6)
            try assertEqual(n100, recipeA)
            try assertEqual(n50.global.exposure, 0.20, accuracy: 1e-6)
            try assertEqual(n50.global.contrast, 1.10, accuracy: 1e-6)
            try assertEqual(n50.splitTone.shadowHue, 350.0, accuracy: 1e-6)

            let back25 = recipeA.interpolated(to: .identity, t: 0.25)
            let back75 = recipeA.interpolated(to: .identity, t: 0.75)
            try assertEqual(back25.film.lutID, "kodak_portra_400")
            try assertEqual(back25.film.lutIntensity, 0.60, accuracy: 1e-6)
            try assertEqual(back75.film.lutID, "kodak_portra_400")
            try assertEqual(back75.film.lutIntensity, 0.20, accuracy: 1e-6)

            let ab25 = recipeA.interpolated(to: recipeB, t: 0.25)
            let ab50 = recipeA.interpolated(to: recipeB, t: 0.50)
            let ab75 = recipeA.interpolated(to: recipeB, t: 0.75)
            try assertEqual(ab25.film.lutID, "kodak_portra_400")
            try assertEqual(ab25.film.lutIntensity, 0.40, accuracy: 1e-6)
            try assertEqual(ab50.film.lutID, "cinestill_800t")
            try assertEqual(ab50.film.lutIntensity, 0.0, accuracy: 1e-6)
            try assertEqual(ab75.film.lutID, "cinestill_800t")
            try assertEqual(ab75.film.lutIntensity, 0.50, accuracy: 1e-6)
            try assertEqual(ab50.splitTone.shadowHue, 0.0, accuracy: 1e-6)
            try assertEqual(ab50.global.exposure, 0.0, accuracy: 1e-6)
            try assertEqual(ab50.global.temperatureDelta, 0.0, accuracy: 1e-6)

            var recipeAStrong = recipeA
            recipeAStrong.film.lutIntensity = 1.0
            let sameMid = recipeA.interpolated(to: recipeAStrong, t: 0.5)
            try assertEqual(sameMid.film.lutID, "kodak_portra_400")
            try assertEqual(sameMid.film.lutIntensity, 0.90, accuracy: 1e-6)
        }
    }
}
