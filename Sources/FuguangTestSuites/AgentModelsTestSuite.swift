import Foundation
import FuguangCore

public enum AgentModelsTestSuite {
    public static func runAll(_ runner: inout TestRunner) {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        runner.run("Core.AgentModels.testTopologyEnumsAndActuatorModeCodec") {
            try assertEqual(ShootingRole.allCases.count, 3)
            try assertEqual(EnvironmentPolicy.allCases.count, 2)
            for role in ShootingRole.allCases {
                try assertFalse(role.displayLabel.isEmpty)
                try assertFalse(role.promptDescription.isEmpty)
            }
            for policy in EnvironmentPolicy.allCases {
                try assertFalse(policy.displayLabel.isEmpty)
                try assertFalse(policy.promptDescription.isEmpty)
            }
            try assertEqual(try decoder.decode(ShootingRole.self, from: Data(#""solo_propped""#.utf8)), .soloPropped)
            try assertEqual(try decoder.decode(EnvironmentPolicy.self, from: Data(#""public_space""#.utf8)), .publicSpace)

            let gimbal = ActuatorMode.dockKitGimbal(
                accessoryName: "Insta360 Flow 2 Pro",
                supportsPan: true,
                supportsTilt: true,
                supportsRoll: false,
                currentYawDeg: 14.5,
                currentPitchDeg: -3.0,
                trackingMode: .left
            )
            try assertTrue(gimbal.isGimbalConnected)
            try assertFalse(gimbal.isStationaryProp)
            try assertEqual(gimbal.defaultShootingRole, .soloGimbal)
            try assertEqual(gimbal.shortAccessoryName, "Flow 2 Pro")
            try assertEqual(gimbal.displayBadge, "Flow 2 Pro")
            try assertEqual(try decoder.decode(ActuatorMode.self, from: try encoder.encode(gimbal)), gimbal)

            let propped = ActuatorMode.stationaryProp(orientationDegrees: 12.0)
            try assertFalse(propped.isGimbalConnected)
            try assertTrue(propped.isStationaryProp)
            try assertEqual(propped.defaultShootingRole, .soloPropped)
            try assertEqual(propped.displayBadge, "固定自拍")
            try assertEqual(try decoder.decode(ActuatorMode.self, from: try encoder.encode(propped)), propped)

            let handheld = ActuatorMode.humanHandheld(orientationDegrees: 42.0)
            try assertFalse(handheld.isGimbalConnected)
            try assertFalse(handheld.isStationaryProp)
            try assertEqual(handheld.defaultShootingRole, .handheldPhotographer)
            try assertEqual(handheld.displayBadge, "手持拍")
            try assertEqual(try decoder.decode(ActuatorMode.self, from: try encoder.encode(handheld)), handheld)

            let snakeProp = try decoder.decode(ActuatorMode.self, from: Data(#"{"type":"stationary_prop","orientation_degrees":"185"}"#.utf8))
            try assertEqual(snakeProp, .stationaryProp(orientationDegrees: 185.0))
            let legacyHuman = try decoder.decode(ActuatorMode.self, from: Data(#"{"type":"humanStand","orientationDegrees":15}"#.utf8))
            try assertEqual(legacyHuman, .humanHandheld(orientationDegrees: 15.0))

            try assertTrue(AgentCaptureStyle.candidMotion.isMultiFrameBurst)
            try assertTrue(AgentCaptureStyle.burstBest.isMultiFrameBurst)
            try assertFalse(AgentCaptureStyle.stillCountdown.isMultiFrameBurst)
            try assertEqual(try decoder.decode(AgentCaptureStyle.self, from: Data(#""candid_motion""#.utf8)), .candidMotion)
            try assertEqual(try decoder.decode(StudioLightMode.self, from: Data(#""screen_ring""#.utf8)), .screenRing)
            try assertEqual(try decoder.decode(StudioLightMode.self, from: Data(#""rear_torch""#.utf8)), .rearTorch)
            try assertEqual(try decoder.decode(StudioLightWarmth.self, from: Data(#""warm""#.utf8)), .warm)
        }

        runner.run("Core.AgentModels.testShootPlanDirectionNoteMaxAttemptsAndMutations") {
            let snakeJSON = """
            {
              "mission_goal": "拍一组窗边电影感人像",
              "target_style": "柯达暖调",
              "room_notes": "左侧大窗柔光，头顶白灯刺眼需要关掉",
              "room_zones": [
                { "yaw_degrees": -60, "label": "左侧大窗", "lighting_note": "柔光极佳", "quality": "excellent" },
                { "yaw_degrees": 200, "label": "后方白墙", "lighting_note": "偏平", "quality": "usable" },
                { "yaw_degrees": 80, "label": "头顶日光灯", "lighting_note": "生硬顶光", "quality": "bad" }
              ],
              "shots": [
                { "id": "s1", "title": "窗边侧颜", "direction_note": "侧身看窗外", "target_framing": "left", "target_zoom": "2.0" },
                { "id": "s2", "title": "回眸近景", "pose_direction": "微微低头看镜头", "target_framing": "center", "target_zoom": 2.0 },
                { "id": "s3", "title": "背影氛围", "direction_note": "靠窗自然站立", "status": "skipped" }
              ]
            }
            """
            var plan = try decoder.decode(ShootPlan.self, from: Data(snakeJSON.utf8))
            try assertEqual(plan.totalCount, 2)
            try assertEqual(plan.roomZones[1].yawDegrees, -160.0, accuracy: 1e-6)
            try assertEqual(plan.shot(withID: "s1")?.directionNote, "侧身看窗外")
            try assertEqual(plan.shot(withID: "s2")?.directionNote, "微微低头看镜头")
            try assertEqual(plan.progressText, "1/2 窗边侧颜")

            try assertEqual(PlannedShot.maxAttempts, 3)
            plan = plan.recordingCapture(shotID: "c1", planShotID: "s1")
            plan = plan.applyingVerdict(planShotID: "s1", shotID: "c1", passed: false, critique: "眨眼了")
            try assertEqual(plan.shot(withID: "s1")?.attempts, 1)
            try assertFalse(plan.shot(withID: "s1")?.hasReachedMaxAttempts ?? true)
            try assertEqual(plan.shot(withID: "s1")?.status, .retaking)

            plan = plan.recordingCapture(shotID: "c2", planShotID: "s1")
            plan = plan.applyingVerdict(planShotID: "s1", shotID: "c2", passed: false, critique: "轻微抖动")
            plan = plan.recordingCapture(shotID: "c3", planShotID: "s1")
            try assertEqual(plan.shot(withID: "s1")?.attempts, 3)
            try assertTrue(plan.shot(withID: "s1")?.hasReachedMaxAttempts ?? false)

            plan = plan.applyingVerdict(planShotID: "s1", shotID: "c3", passed: true, critique: "眼神通透")
            try assertEqual(plan.shot(withID: "s1")?.status, .passed)
            try assertEqual(plan.shot(withID: "s1")?.winningShotID, "c3")
            try assertEqual(plan.passedCount, 1)
            try assertEqual(plan.progressText, "2/2 回眸近景")

            let merged = ShootPlan(
                missionGoal: "",
                shots: [
                    PlannedShot(id: "s1", title: "窗边侧颜"),
                    PlannedShot(id: "s2", title: "回眸近景", directionNote: "放松笑一下")
                ]
            ).mergedPreservingProgress(from: plan)
            try assertEqual(merged.shot(withID: "s1")?.attempts, 3)
            try assertEqual(merged.shot(withID: "s1")?.status, .passed)
            try assertEqual(merged.shot(withID: "s2")?.directionNote, "放松笑一下")

            let completed = merged.applyingVerdict(planShotID: "s2", shotID: "c4", passed: true, critique: "完美")
            try assertTrue(completed.isComplete)
            try assertEqual(completed.progressText, "2/2 全部通过")
            try assertEqual(try decoder.decode(ShootPlan.self, from: try encoder.encode(completed)), completed)
        }

        runner.run("Core.AgentModels.testExactTenAgentToolNamesAndRoundTrip") {
            let expected: [(AgentToolName, String, Bool)] = [
                (.observeScene, "observe_scene", true),
                (.scanEnvironment, "scan_environment", true),
                (.moveCamera, "move_camera", true),
                (.configureCamera, "configure_camera", false),
                (.controlStudioLight, "control_studio_light", false),
                (.updateShootPlan, "update_shoot_plan", false),
                (.speakAndDirect, "speak_and_direct", false),
                (.captureShot, "capture_shot", true),
                (.markShotVerdict, "mark_shot_verdict", false),
                (.finishShoot, "finish_shoot", false)
            ]

            try assertEqual(AgentToolName.allCases.count, 10)
            for (tool, raw, returnsVisual) in expected {
                try assertEqual(tool.rawValue, raw)
                try assertEqual(tool.returnsVisualObservation, returnsVisual)
                try assertFalse(tool.displayLabel.isEmpty)
                let data = try encoder.encode(tool)
                try assertEqual(String(data: data, encoding: .utf8), "\"\(raw)\"")
                try assertEqual(try decoder.decode(AgentToolName.self, from: data), tool)
            }
            try assertEqual(AgentToolName(tolerant: "configureCamera"), .configureCamera)
            try assertEqual(AgentToolName(tolerant: "CONTROL_STUDIO_LIGHT"), .controlStudioLight)
            try assertNil(AgentToolName(tolerant: "set_subject_tracking"))
            try assertNil(AgentToolName(tolerant: "set_camera_optics"))
            try assertNil(AgentToolName(tolerant: "wait_for_condition"))
            try assertThrows(try decoder.decode(AgentToolName.self, from: Data(#""wait_for_condition""#.utf8)))
        }

        runner.run("Core.AgentModels.testLightweightSnapshotCaptureOutcomeAndRoleArrowRules") {
            let shot1 = CapturedAgentShot(shotID: "shot_1", planShotID: "s1", phAssetLocalID: "PH-1", thumbnailData: Data([0x01, 0x02]))
                .withVerdict(passed: false, reason: "眨眼了")
            let shot2 = CapturedAgentShot(shotID: "shot_2", planShotID: "s1", phAssetLocalID: "PH-2", thumbnailData: Data([0x03, 0x04]))
                .withVerdict(passed: true, reason: "眼神通透")
            let outcome = AgentCaptureOutcome(shot: shot2, inspectionJPEG: Data(repeating: 0xAA, count: 1024))
            try assertEqual(outcome.shot.id, "shot_2")
            try assertEqual(outcome.shot.thumbnailData?.count, 2)
            try assertEqual(outcome.inspectionJPEG.count, 1024)

            let handheldSnap = AgentSessionSnapshot(
                phase: .movingCamera,
                actuatorMode: .humanHandheld(orientationDegrees: 10),
                environmentPolicy: .publicSpace,
                isRearCameraBlindMode: false,
                studioLightMode: .screenRing,
                studioLightWarmth: .warm,
                studioLightIntensity: 1.5,
                humanMoveDirection: .right,
                humanMoveHint: "往右移",
                capturedShots: [shot1, shot2],
                topShotIDs: ["shot_2", "shot_2", "missing"]
            )
            try assertEqual(handheldSnap.shootingRole, .handheldPhotographer)
            try assertEqual(handheldSnap.studioLightIntensity, 1.0, accuracy: 1e-6)
            try assertTrue(handheldSnap.shouldShowHumanMoveArrow)
            try assertEqual(handheldSnap.topShots.map(\.shotID), ["shot_2"])
            try assertEqual(handheldSnap.rejectedShots.map(\.shotID), ["shot_1"])

            var proppedSnap = handheldSnap
            proppedSnap.actuatorMode = .stationaryProp(orientationDegrees: 0)
            proppedSnap.shootingRole = .soloPropped
            try assertFalse(proppedSnap.shouldShowHumanMoveArrow)

            var gimbalSnap = handheldSnap
            gimbalSnap.actuatorMode = .dockKitGimbal(
                accessoryName: "Insta360 Flow 2 Pro",
                supportsPan: true,
                supportsTilt: true,
                supportsRoll: false,
                currentYawDeg: 0,
                currentPitchDeg: 0,
                trackingMode: .automatic
            )
            gimbalSnap.shootingRole = .soloGimbal
            try assertFalse(gimbalSnap.shouldShowHumanMoveArrow)

            let speak = AgentSpeakResult(heardReply: "  好了  ", triggerReason: "user_ready", latestFrameJPEG: Data([0xFF, 0xD8]))
            try assertEqual(speak.heardReply, "好了")
            try assertEqual(speak.triggerReason, "user_ready")
            try assertEqual(speak.latestFrameJPEG?.count, 2)
        }
    }
}
