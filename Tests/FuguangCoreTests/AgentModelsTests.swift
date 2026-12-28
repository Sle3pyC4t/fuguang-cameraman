import Foundation
import XCTest
@testable import FuguangCore

final class AgentModelsTests: XCTestCase {

    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    func testTopologyEnumsAndActuatorModeCodec() throws {
        // ShootingRole & EnvironmentPolicy
        XCTAssertEqual(ShootingRole.allCases.count, 3)
        XCTAssertEqual(EnvironmentPolicy.allCases.count, 2)
        for role in ShootingRole.allCases {
            XCTAssertFalse(role.displayLabel.isEmpty)
            XCTAssertFalse(role.promptDescription.isEmpty)
        }
        for policy in EnvironmentPolicy.allCases {
            XCTAssertFalse(policy.displayLabel.isEmpty)
            XCTAssertFalse(policy.promptDescription.isEmpty)
        }
        XCTAssertEqual(try decoder.decode(ShootingRole.self, from: Data(#""solo_propped""#.utf8)), .soloPropped)
        XCTAssertEqual(try decoder.decode(EnvironmentPolicy.self, from: Data(#""public_space""#.utf8)), .publicSpace)

        // ActuatorMode: 3 explicit modes with plain-Chinese badges (never "人肉支架模式")
        let gimbal = ActuatorMode.dockKitGimbal(
            accessoryName: "Insta360 Flow 2 Pro",
            supportsPan: true,
            supportsTilt: true,
            supportsRoll: false,
            currentYawDeg: 14.5,
            currentPitchDeg: -3.0,
            trackingMode: .left
        )
        XCTAssertTrue(gimbal.isGimbalConnected)
        XCTAssertFalse(gimbal.isStationaryProp)
        XCTAssertEqual(gimbal.defaultShootingRole, .soloGimbal)
        XCTAssertEqual(gimbal.shortAccessoryName, "Flow 2 Pro")
        XCTAssertEqual(gimbal.displayBadge, "Flow 2 Pro")
        XCTAssertEqual(try decoder.decode(ActuatorMode.self, from: try encoder.encode(gimbal)), gimbal)

        let propped = ActuatorMode.stationaryProp(orientationDegrees: 12.0)
        XCTAssertFalse(propped.isGimbalConnected)
        XCTAssertTrue(propped.isStationaryProp)
        XCTAssertEqual(propped.defaultShootingRole, .soloPropped)
        XCTAssertEqual(propped.displayBadge, "固定自拍")
        XCTAssertEqual(try decoder.decode(ActuatorMode.self, from: try encoder.encode(propped)), propped)

        let handheld = ActuatorMode.humanHandheld(orientationDegrees: 42.0)
        XCTAssertFalse(handheld.isGimbalConnected)
        XCTAssertFalse(handheld.isStationaryProp)
        XCTAssertEqual(handheld.defaultShootingRole, .handheldPhotographer)
        XCTAssertEqual(handheld.displayBadge, "手持拍")
        XCTAssertEqual(try decoder.decode(ActuatorMode.self, from: try encoder.encode(handheld)), handheld)

        // Snake-case & legacy decoding
        let snakeProp = try decoder.decode(ActuatorMode.self, from: Data(#"{"type":"stationary_prop","orientation_degrees":"185"}"#.utf8))
        XCTAssertEqual(snakeProp, .stationaryProp(orientationDegrees: 185.0))
        let legacyHuman = try decoder.decode(ActuatorMode.self, from: Data(#"{"type":"humanStand","orientationDegrees":15}"#.utf8))
        XCTAssertEqual(legacyHuman, .humanHandheld(orientationDegrees: 15.0))

        // Capture style & studio light enums
        XCTAssertTrue(AgentCaptureStyle.candidMotion.isMultiFrameBurst)
        XCTAssertTrue(AgentCaptureStyle.burstBest.isMultiFrameBurst)
        XCTAssertFalse(AgentCaptureStyle.stillCountdown.isMultiFrameBurst)
        XCTAssertEqual(try decoder.decode(AgentCaptureStyle.self, from: Data(#""candid_motion""#.utf8)), .candidMotion)
        XCTAssertEqual(try decoder.decode(StudioLightMode.self, from: Data(#""screen_ring""#.utf8)), .screenRing)
        XCTAssertEqual(try decoder.decode(StudioLightMode.self, from: Data(#""rear_torch""#.utf8)), .rearTorch)
        XCTAssertEqual(try decoder.decode(StudioLightWarmth.self, from: Data(#""warm""#.utf8)), .warm)
    }

    func testShootPlanDirectionNoteMaxAttemptsAndMutations() throws {
        // Accepts both new `direction_note` and legacy `pose_direction`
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
        XCTAssertEqual(plan.totalCount, 2)
        XCTAssertEqual(plan.roomZones[1].yawDegrees, -160.0, accuracy: 1e-6)
        XCTAssertEqual(plan.shot(withID: "s1")?.directionNote, "侧身看窗外")
        XCTAssertEqual(plan.shot(withID: "s2")?.directionNote, "微微低头看镜头")
        XCTAssertEqual(plan.progressText, "1/2 窗边侧颜")

        // Track attempts up to maxAttempts == 3
        XCTAssertEqual(PlannedShot.maxAttempts, 3)
        plan = plan.recordingCapture(shotID: "c1", planShotID: "s1")
        plan = plan.applyingVerdict(planShotID: "s1", shotID: "c1", passed: false, critique: "眨眼了")
        XCTAssertEqual(plan.shot(withID: "s1")?.attempts, 1)
        XCTAssertFalse(plan.shot(withID: "s1")?.hasReachedMaxAttempts ?? true)
        XCTAssertEqual(plan.shot(withID: "s1")?.status, .retaking)

        plan = plan.recordingCapture(shotID: "c2", planShotID: "s1")
        plan = plan.applyingVerdict(planShotID: "s1", shotID: "c2", passed: false, critique: "轻微抖动")
        plan = plan.recordingCapture(shotID: "c3", planShotID: "s1")
        XCTAssertEqual(plan.shot(withID: "s1")?.attempts, 3)
        XCTAssertTrue(plan.shot(withID: "s1")?.hasReachedMaxAttempts ?? false)

        plan = plan.applyingVerdict(planShotID: "s1", shotID: "c3", passed: true, critique: "眼神通透")
        XCTAssertEqual(plan.shot(withID: "s1")?.status, .passed)
        XCTAssertEqual(plan.shot(withID: "s1")?.winningShotID, "c3")
        XCTAssertEqual(plan.passedCount, 1)
        XCTAssertEqual(plan.progressText, "2/2 回眸近景")

        // Merge preserves attempts & winner
        let merged = ShootPlan(
            missionGoal: "",
            shots: [
                PlannedShot(id: "s1", title: "窗边侧颜"),
                PlannedShot(id: "s2", title: "回眸近景", directionNote: "放松笑一下")
            ]
        ).mergedPreservingProgress(from: plan)
        XCTAssertEqual(merged.shot(withID: "s1")?.attempts, 3)
        XCTAssertEqual(merged.shot(withID: "s1")?.status, .passed)
        XCTAssertEqual(merged.shot(withID: "s2")?.directionNote, "放松笑一下")

        let completed = merged.applyingVerdict(planShotID: "s2", shotID: "c4", passed: true, critique: "完美")
        XCTAssertTrue(completed.isComplete)
        XCTAssertEqual(completed.progressText, "2/2 全部通过")
        XCTAssertEqual(try decoder.decode(ShootPlan.self, from: try encoder.encode(completed)), completed)
    }

    func testExactTenAgentToolNamesAndRoundTrip() throws {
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

        XCTAssertEqual(AgentToolName.allCases.count, 10)
        for (tool, raw, returnsVisual) in expected {
            XCTAssertEqual(tool.rawValue, raw)
            XCTAssertEqual(tool.returnsVisualObservation, returnsVisual)
            XCTAssertFalse(tool.displayLabel.isEmpty)
            let data = try encoder.encode(tool)
            XCTAssertEqual(String(data: data, encoding: .utf8), "\"\(raw)\"")
            XCTAssertEqual(try decoder.decode(AgentToolName.self, from: data), tool)
        }

        XCTAssertEqual(AgentToolName(tolerant: "configureCamera"), .configureCamera)
        XCTAssertEqual(AgentToolName(tolerant: "CONTROL_STUDIO_LIGHT"), .controlStudioLight)
        // Obsolete removed tools must NOT parse
        XCTAssertNil(AgentToolName(tolerant: "set_subject_tracking"))
        XCTAssertNil(AgentToolName(tolerant: "set_camera_optics"))
        XCTAssertNil(AgentToolName(tolerant: "wait_for_condition"))
        XCTAssertThrowsError(try decoder.decode(AgentToolName.self, from: Data(#""wait_for_condition""#.utf8)))
    }

    func testLightweightSnapshotCaptureOutcomeAndRoleArrowRules() {
        let shot1 = CapturedAgentShot(shotID: "shot_1", planShotID: "s1", phAssetLocalID: "PH-1", thumbnailData: Data([0x01, 0x02]))
            .withVerdict(passed: false, reason: "眨眼了")
        let shot2 = CapturedAgentShot(shotID: "shot_2", planShotID: "s1", phAssetLocalID: "PH-2", thumbnailData: Data([0x03, 0x04]))
            .withVerdict(passed: true, reason: "眼神通透")
        let outcome = AgentCaptureOutcome(shot: shot2, inspectionJPEG: Data(repeating: 0xAA, count: 1024))
        XCTAssertEqual(outcome.shot.id, "shot_2")
        XCTAssertEqual(outcome.shot.thumbnailData?.count, 2)
        XCTAssertEqual(outcome.inspectionJPEG.count, 1024)

        // Handheld moving -> arrow visible
        let handheldSnap = AgentSessionSnapshot(
            phase: .movingCamera,
            actuatorMode: .humanHandheld(orientationDegrees: 10),
            environmentPolicy: .publicSpace,
            isRearCameraBlindMode: false,
            studioLightMode: .screenRing,
            studioLightWarmth: .warm,
            studioLightIntensity: 1.5, // clamped to 1.0
            humanMoveDirection: .right,
            humanMoveHint: "往右移",
            capturedShots: [shot1, shot2],
            topShotIDs: ["shot_2", "shot_2", "missing"]
        )
        XCTAssertEqual(handheldSnap.shootingRole, .handheldPhotographer)
        XCTAssertEqual(handheldSnap.studioLightIntensity, 1.0, accuracy: 1e-6)
        XCTAssertTrue(handheldSnap.shouldShowHumanMoveArrow)
        XCTAssertEqual(handheldSnap.topShots.map(\.shotID), ["shot_2"])
        XCTAssertEqual(handheldSnap.rejectedShots.map(\.shotID), ["shot_1"])

        // Stationary propped phone -> NEVER show human move arrow!
        var proppedSnap = handheldSnap
        proppedSnap.actuatorMode = .stationaryProp(orientationDegrees: 0)
        proppedSnap.shootingRole = .soloPropped
        XCTAssertFalse(proppedSnap.shouldShowHumanMoveArrow)

        // Gimbal -> NEVER show human move arrow!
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
        XCTAssertFalse(gimbalSnap.shouldShowHumanMoveArrow)

        // Speak result with waitForReady metadata
        let speak = AgentSpeakResult(heardReply: "  好了  ", triggerReason: "user_ready", latestFrameJPEG: Data([0xFF, 0xD8]))
        XCTAssertEqual(speak.heardReply, "好了")
        XCTAssertEqual(speak.triggerReason, "user_ready")
        XCTAssertEqual(speak.latestFrameJPEG?.count, 2)
    }
}
