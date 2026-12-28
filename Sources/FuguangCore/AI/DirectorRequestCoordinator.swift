import Foundation

// MARK: - Viewfinder Request Preemption Coordinator

/// Coordinates live viewfinder director calls so that a newer request automatically cancels
/// any superseded in-flight request, maintains text-only short-term session memory, and applies
/// deterministic anti-flip-flop stabilization between consecutive cues.
public actor DirectorRequestCoordinator {
    private let client: any DeepSeekClientProtocol
    private var sessionMemory: DirectorSessionMemory
    private let nowProvider: @Sendable () -> Date
    private var currentTask: Task<DirectorDecision, Error>?
    private var latestGeneration: UInt64 = 0

    public init(
        client: any DeepSeekClientProtocol,
        sessionMemory: DirectorSessionMemory = DirectorSessionMemory(),
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.client = client
        self.sessionMemory = sessionMemory
        self.nowProvider = nowProvider
    }

    /// Starts a new viewfinder director request, injects non-expired text-only session memory,
    /// cancels any previous in-flight request, stabilizes opposite-direction flip-flops, and
    /// records the completed decision into short-term session memory.
    /// If preempted by an even newer call before returning, throws `DeepSeekError.cancelled`.
    public func requestAnalysis(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String? = nil,
        selectedSubject: UserSubjectSelection? = nil
    ) async throws -> DirectorDecision {
        try await runAnalysis(
            imageData: imageData,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent,
            isVerificationPass: false,
            verificationRound: 0,
            selectedSubject: selectedSubject
        )
    }

    /// Executes a Verify-on-Align visual check after the user moves into the motion reticle
    /// sweet spot, verifying whether prior defects are truly resolved before locking in `"完美"`.
    public func verifyAlignment(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        verificationRound: Int = 1,
        selectedSubject: UserSubjectSelection? = nil
    ) async throws -> DirectorDecision {
        try await runAnalysis(
            imageData: imageData,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: nil,
            isVerificationPass: true,
            verificationRound: max(1, verificationRound),
            selectedSubject: selectedSubject
        )
    }

    private func runAnalysis(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String?,
        isVerificationPass: Bool,
        verificationRound: Int,
        selectedSubject: UserSubjectSelection?
    ) async throws -> DirectorDecision {
        latestGeneration &+= 1
        let generation = latestGeneration

        currentTask?.cancel()

        let requestTime = nowProvider()
        let snapshot = sessionMemory.pruneAndSnapshot(now: requestTime)
        let contextToSend: DirectorSessionSnapshot? = snapshot.isEmpty ? nil : snapshot

        let client = self.client
        let task = Task<DirectorDecision, Error> {
            try Task.checkCancellation()
            return try await client.analyzeViewfinder(
                imageData: imageData,
                telemetry: telemetry,
                capabilities: capabilities,
                userIntent: userIntent,
                sessionContext: contextToSend,
                isVerificationPass: isVerificationPass,
                selectedSubject: selectedSubject
            )
        }
        currentTask = task

        do {
            let rawDecision = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }

            guard generation == latestGeneration else {
                throw DeepSeekError.cancelled
            }
            let completionTime = nowProvider()
            let stabilized = sessionMemory.stabilize(
                decision: rawDecision,
                now: completionTime,
                verificationRound: verificationRound
            )
            sessionMemory.record(decision: stabilized, userIntent: userIntent, now: completionTime)
            clearTaskIfMatching(generation: generation)
            return stabilized
        } catch is CancellationError {
            clearTaskIfMatching(generation: generation)
            throw DeepSeekError.cancelled
        } catch {
            clearTaskIfMatching(generation: generation)
            throw error
        }
    }

    /// Cancels any in-flight director task and clears framing turn history after a photo is captured
    /// while retaining any active spoken/text style preference for consecutive shots.
    public func recordShutterCaptured() {
        cancelCurrent()
        sessionMemory.recordShutterCaptured()
    }

    /// Cancels any in-flight director task and resets session framing history
    /// (also clearing active user preference unless `preserveUserPreference` is true).
    public func resetSession(preserveUserPreference: Bool = false) {
        cancelCurrent()
        sessionMemory.reset(preserveUserPreference: preserveUserPreference)
    }

    /// Returns a snapshot of current non-expired short-term session state.
    public func currentSessionSnapshot() -> DirectorSessionSnapshot {
        sessionMemory.snapshot(now: nowProvider())
    }

    /// Cancels any currently running viewfinder analysis request.
    public func cancelCurrent() {
        latestGeneration &+= 1
        currentTask?.cancel()
        currentTask = nil
    }

    public var hasInFlightRequest: Bool {
        currentTask != nil
    }

    private func clearTaskIfMatching(generation: UInt64) {
        if latestGeneration == generation {
            currentTask = nil
        }
    }
}
