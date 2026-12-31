import Foundation

// MARK: - Assertion Failure

public struct TestAssertionFailure: Error, CustomStringConvertible, Sendable {
    public let message: String
    public let file: String
    public let line: UInt

    public init(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        self.message = message
        self.file = "\(file)"
        self.line = line
    }

    public var description: String {
        let filename = (file as NSString).lastPathComponent
        return "\(filename):\(line): \(message)"
    }
}

// MARK: - Lightweight Assertion Helpers

public func fail(
    _ message: String,
    file: StaticString = #filePath,
    line: UInt = #line
) throws -> Never {
    throw TestAssertionFailure(message, file: file, line: line)
}

public func assertTrue(
    _ condition: @autoclosure () throws -> Bool,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    guard try condition() else {
        let detail = message()
        throw TestAssertionFailure(
            detail.isEmpty ? "Expected condition to be true" : "Expected true: \(detail)",
            file: file,
            line: line
        )
    }
}

public func assertFalse(
    _ condition: @autoclosure () throws -> Bool,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    guard !(try condition()) else {
        let detail = message()
        throw TestAssertionFailure(
            detail.isEmpty ? "Expected condition to be false" : "Expected false: \(detail)",
            file: file,
            line: line
        )
    }
}

public func assertNil<T>(
    _ expression: @autoclosure () throws -> T?,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    if let value = try expression() {
        let detail = message()
        throw TestAssertionFailure(
            detail.isEmpty ? "Expected nil, got \(value)" : "Expected nil, got \(value) — \(detail)",
            file: file,
            line: line
        )
    }
}

@discardableResult
public func assertNotNil<T>(
    _ expression: @autoclosure () throws -> T?,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws -> T {
    guard let value = try expression() else {
        let detail = message()
        throw TestAssertionFailure(
            detail.isEmpty ? "Expected non-nil value" : "Expected non-nil: \(detail)",
            file: file,
            line: line
        )
    }
    return value
}

public func assertEqual<T: Equatable>(
    _ actual: @autoclosure () throws -> T,
    _ expected: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try actual()
    let b = try expected()
    guard a == b else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) == (\(b))\(suffix)", file: file, line: line)
    }
}

public func assertNotEqual<T: Equatable>(
    _ actual: @autoclosure () throws -> T,
    _ unexpected: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try actual()
    let b = try unexpected()
    guard a != b else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) != (\(b))\(suffix)", file: file, line: line)
    }
}

public func assertEqual<T: FloatingPoint>(
    _ actual: @autoclosure () throws -> T,
    _ expected: @autoclosure () throws -> T,
    accuracy: T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try actual()
    let b = try expected()
    guard !a.isNaN, !b.isNaN, abs(a - b) <= accuracy else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) == (\(b)) ± \(accuracy)\(suffix)", file: file, line: line)
    }
}

public func assertGreaterThan<T: Comparable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try lhs()
    let b = try rhs()
    guard a > b else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) > (\(b))\(suffix)", file: file, line: line)
    }
}

public func assertGreaterThanOrEqual<T: Comparable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try lhs()
    let b = try rhs()
    guard a >= b else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) >= (\(b))\(suffix)", file: file, line: line)
    }
}

public func assertLessThan<T: Comparable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try lhs()
    let b = try rhs()
    guard a < b else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) < (\(b))\(suffix)", file: file, line: line)
    }
}

public func assertLessThanOrEqual<T: Comparable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try lhs()
    let b = try rhs()
    guard a <= b else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) <= (\(b))\(suffix)", file: file, line: line)
    }
}

public func assertThrows<T>(
    _ expression: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line,
    errorHandler: ((Error) throws -> Void)? = nil
) throws {
    do {
        _ = try expression()
    } catch {
        if let errorHandler {
            try errorHandler(error)
        }
        return
    }
    let detail = message()
    let suffix = detail.isEmpty ? "" : " — \(detail)"
    throw TestAssertionFailure("Expected expression to throw an error\(suffix)", file: file, line: line)
}

public func assertThrowsAsync<T>(
    _ expression: () async throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line,
    errorHandler: ((Error) throws -> Void)? = nil
) async throws {
    do {
        _ = try await expression()
    } catch {
        if let errorHandler {
            try errorHandler(error)
        }
        return
    }
    let detail = message()
    let suffix = detail.isEmpty ? "" : " — \(detail)"
    throw TestAssertionFailure("Expected async expression to throw an error\(suffix)", file: file, line: line)
}

// MARK: - Structured Results & Suite Registry

public struct TestFailure: Equatable, Sendable {
    public let name: String
    public let reason: String

    public init(name: String, reason: String) {
        self.name = name
        self.reason = reason
    }
}

public struct TestRunSummary: Equatable, Sendable {
    public let passed: Int
    public let failed: Int
    public let skipped: Int
    public let elapsedSeconds: Double
    public let failures: [TestFailure]

    public var totalExecuted: Int { passed + failed }
    public var exitCode: Int32 { failed == 0 ? 0 : 1 }

    public init(
        passed: Int,
        failed: Int,
        skipped: Int,
        elapsedSeconds: Double,
        failures: [TestFailure]
    ) {
        self.passed = passed
        self.failed = failed
        self.skipped = skipped
        self.elapsedSeconds = elapsedSeconds
        self.failures = failures
    }
}

public struct TestSuiteDescriptor: Sendable {
    public let id: String
    public let title: String
    public let run: @Sendable (inout TestRunner) async -> Void

    public init(
        id: String,
        title: String,
        run: @escaping @Sendable (inout TestRunner) async -> Void
    ) {
        self.id = id
        self.title = title
        self.run = run
    }
}

// MARK: - TestRunner

public struct TestRunner: Sendable {
    public private(set) var passed: Int = 0
    public private(set) var failed: Int = 0
    public private(set) var skipped: Int = 0
    public private(set) var failures: [TestFailure] = []
    public let filter: String?
    public let verbose: Bool
    private let startTime: Date = Date()

    public init(filter: String? = nil, verbose: Bool = true) {
        self.filter = filter?.isEmpty == true ? nil : filter
        self.verbose = verbose
    }

    public mutating func run(_ name: String, _ body: () throws -> Void) {
        guard shouldRun(name) else {
            skipped += 1
            return
        }
        let t0 = Date()
        do {
            try body()
            passed += 1
            if verbose {
                let ms = Date().timeIntervalSince(t0) * 1000.0
                print(String(format: "  [PASS] %@ (%.2f ms)", name, ms))
            }
        } catch {
            failed += 1
            let reason = "\(error)"
            failures.append(TestFailure(name: name, reason: reason))
            if verbose {
                print("  [FAIL] \(name)\n         \(reason)")
            }
        }
    }

    public mutating func runAsync(_ name: String, _ body: () async throws -> Void) async {
        guard shouldRun(name) else {
            skipped += 1
            return
        }
        let t0 = Date()
        do {
            try await body()
            passed += 1
            if verbose {
                let ms = Date().timeIntervalSince(t0) * 1000.0
                print(String(format: "  [PASS] %@ (%.2f ms)", name, ms))
            }
        } catch {
            failed += 1
            let reason = "\(error)"
            failures.append(TestFailure(name: name, reason: reason))
            if verbose {
                print("  [FAIL] \(name)\n         \(reason)")
            }
        }
    }

    public mutating func test(_ name: String, _ body: () async throws -> Void) async {
        await runAsync(name, body)
    }

    public func makeSummary() -> TestRunSummary {
        TestRunSummary(
            passed: passed,
            failed: failed,
            skipped: skipped,
            elapsedSeconds: Date().timeIntervalSince(startTime),
            failures: failures
        )
    }

    public func printSummary() -> Int32 {
        let summary = makeSummary()
        print("")
        print("========================================")
        print(
            String(
                format: "FuguangTestRunner: %d/%d passed, %d failed, %d skipped (%.3fs)",
                summary.passed,
                summary.totalExecuted,
                summary.failed,
                summary.skipped,
                summary.elapsedSeconds
            )
        )
        if !summary.failures.isEmpty {
            print("Failures:")
            for item in summary.failures {
                print("  - \(item.name): \(item.reason)")
            }
        }
        print("========================================")
        return summary.exitCode
    }

    private func shouldRun(_ name: String) -> Bool {
        guard let filter else { return true }
        return name.localizedCaseInsensitiveContains(filter)
    }
}

// MARK: - Single-Source Suite Registry

public enum FuguangTestRegistry {
    public static let allSuites: [TestSuiteDescriptor] = [
        TestSuiteDescriptor(id: "core_codec", title: "Core Models & Codecs") { runner in
            CoreCodecTestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "exposure", title: "ExposureSolver & OpticalIntent") { runner in
            ExposureTestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "motion", title: "MotionMath & GuidanceStateMachine") { runner in
            MotionTestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "agent_models", title: "V4.0 AgentModels") { runner in
            AgentModelsTestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "grading", title: "GradingEngine, FilmEffects & Masks") { runner in
            await GradingTestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "film_dna", title: "3D LUTs, Annotation & Film DNA") { runner in
            FilmDNATestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "director_core_ai", title: "DeepSeek Director Core & Session Memory") { runner in
            await DirectorCoreAITestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "director_subject_ai", title: "DeepSeek Director Subject Disambiguation & V3.0") { runner in
            await DirectorSubjectAITestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "director_physics_ai", title: "DeepSeek Director Spatial Physics & Zoom Guards") { runner in
            await DirectorPhysicsGuardsTestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "creative_ai", title: "DeepSeek Darkroom, Burst, ContactSheet & DNA") { runner in
            await CreativeAITestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "agent_runtime", title: "V4.0 AgentRuntime & Swarm Loop") { runner in
            await AgentRuntimeTestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "diagnostics_hardware_math", title: "V4.0.3 Diagnostics, DockKit Math & Voice Echo") { runner in
            await DiagnosticsAndHardwareMathTestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "qwen_realtime", title: "V5.0 Qwen-Omni Realtime Protocol & Session") { runner in
            await QwenRealtimeTestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "qwen_realtime_sim", title: "V5.1 Qwen-Omni Behavioral Timeline Simulations") { runner in
            await QwenRealtimeSimulationTestSuite.runAll(&runner)
        },
        TestSuiteDescriptor(id: "qwen_vision_critic", title: "V5.2 Dual-Brain Vision Critic & Safety Nets") { runner in
            await QwenVisionCriticTestSuite.runAll(&runner)
        }
    ]

    public static func runSuite(
        id: String,
        filter: String? = nil,
        verbose: Bool = false
    ) async -> TestRunSummary {
        var runner = TestRunner(filter: filter, verbose: verbose)
        if let suite = allSuites.first(where: { $0.id == id }) {
            if verbose { print("\n[\(suite.title)]") }
            await suite.run(&runner)
        }
        return runner.makeSummary()
    }

    public static func runAll(
        filter: String? = nil,
        verbose: Bool = true
    ) async -> TestRunSummary {
        var runner = TestRunner(filter: filter, verbose: verbose)
        for suite in allSuites {
            if verbose { print("\n[\(suite.title)]") }
            await suite.run(&runner)
        }
        if verbose {
            _ = runner.printSummary()
        }
        return runner.makeSummary()
    }
}

public func runSuites(filter: String? = nil, verbose: Bool = true) async -> TestRunSummary {
    await FuguangTestRegistry.runAll(filter: filter, verbose: verbose)
}
