import XCTest
import FuguangCore
import FuguangTestSuites

/// Thin XCTest bridge executing the single-source-of-truth `FuguangTestSuites` target on Xcode / CI.
/// Zero duplicated assertions — every test lives once in `Sources/FuguangTestSuites/`.
final class FuguangCoreTests: XCTestCase {
    func testCoreCodecSuite() async {
        await assertSuitePassed(id: "core_codec")
    }

    func testExposureSuite() async {
        await assertSuitePassed(id: "exposure")
    }

    func testMotionSuite() async {
        await assertSuitePassed(id: "motion")
    }

    func testAgentModelsSuite() async {
        await assertSuitePassed(id: "agent_models")
    }

    func testGradingSuite() async {
        await assertSuitePassed(id: "grading")
    }

    func testFilmDNASuite() async {
        await assertSuitePassed(id: "film_dna")
    }

    func testDirectorCoreAISuite() async {
        await assertSuitePassed(id: "director_core_ai")
    }

    func testDirectorSubjectAISuite() async {
        await assertSuitePassed(id: "director_subject_ai")
    }

    func testDirectorPhysicsGuardsSuite() async {
        await assertSuitePassed(id: "director_physics_ai")
    }

    func testCreativeAISuite() async {
        await assertSuitePassed(id: "creative_ai")
    }

    func testAgentRuntimeSuite() async {
        await assertSuitePassed(id: "agent_runtime")
    }

    func testDiagnosticsAndHardwareMathSuite() async {
        await assertSuitePassed(id: "diagnostics_hardware_math")
    }

    func testQwenRealtimeSuite() async {
        await assertSuitePassed(id: "qwen_realtime")
    }

    func testQwenRealtimeSimulationSuite() async {
        await assertSuitePassed(id: "qwen_realtime_sim")
    }

    func testQwenVisionCriticSuite() async {
        await assertSuitePassed(id: "qwen_vision_critic")
    }

    // MARK: - Bridge Helper

    private func assertSuitePassed(
        id: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let summary = await FuguangTestRegistry.runSuite(id: id, verbose: false)
        XCTAssertTrue(
            summary.totalExecuted > 0,
            "Suite '\(id)' executed 0 tests — check FuguangTestRegistry registration.",
            file: file,
            line: line
        )
        for failure in summary.failures {
            XCTFail("\(failure.name): \(failure.reason)", file: file, line: line)
        }
    }
}
