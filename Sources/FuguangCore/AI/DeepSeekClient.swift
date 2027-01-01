@preconcurrency import Foundation

// MARK: - Protocol

/// Production client contract for DeepSeek V4.1 Flash (`deepseek-flash`) vision & darkroom operations.
public protocol DeepSeekClientProtocol: Sendable {
    func analyzeViewfinder(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String?,
        sessionContext: DirectorSessionSnapshot?,
        isVerificationPass: Bool,
        selectedSubject: UserSubjectSelection?
    ) async throws -> DirectorDecision

    func generateColorRecipe(
        imageData: Data,
        telemetry: CameraTelemetry?,
        userIntent: String?,
        enableThinking: Bool
    ) async throws -> ColorRecipe

    func refineColorRecipe(
        currentRecipe: ColorRecipe,
        conversationHistory: [ChatTurnDTO],
        userIntent: String,
        enableThinking: Bool
    ) async throws -> ColorRecipe

    func selectBestBurstShot(
        images: [Data],
        userIntent: String?
    ) async throws -> BurstSelectionResult

    func generateMasterContactSheet(
        imageData: Data,
        telemetry: CameraTelemetry,
        masks: [String],
        baseRecipe: ColorRecipe
    ) async throws -> MasterContactSheetResult

    func extractFilmDNA(referenceImageData: Data) async throws -> FilmDNARecipe

    /// V4.0: One step of the continuous multi-turn Vision + Tool-Calling agent loop.
    func runAgentToolStep(
        messages: [AgentWireMessage],
        tools: [AgentToolDefinition],
        enableThinking: Bool,
        maxTokens: Int
    ) async throws -> AgentModelTurn

    func testConnection() async throws -> Bool
}

public extension DeepSeekClientProtocol {
    func generateMasterContactSheet(
        imageData: Data,
        telemetry: CameraTelemetry = .neutral,
        masks: [String] = [],
        baseRecipe: ColorRecipe = .identity
    ) async throws -> MasterContactSheetResult {
        try await generateMasterContactSheet(
            imageData: imageData,
            telemetry: telemetry,
            masks: masks,
            baseRecipe: baseRecipe
        )
    }
    func analyzeViewfinder(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String? = nil,
        sessionContext: DirectorSessionSnapshot? = nil,
        isVerificationPass: Bool = false
    ) async throws -> DirectorDecision {
        try await analyzeViewfinder(
            imageData: imageData,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent,
            sessionContext: sessionContext,
            isVerificationPass: isVerificationPass,
            selectedSubject: nil
        )
    }

    func generateColorRecipe(
        imageData: Data,
        telemetry: CameraTelemetry? = nil,
        userIntent: String? = nil,
        enableThinking: Bool = true
    ) async throws -> ColorRecipe {
        try await generateColorRecipe(
            imageData: imageData,
            telemetry: telemetry,
            userIntent: userIntent,
            enableThinking: enableThinking
        )
    }

    func refineColorRecipe(
        currentRecipe: ColorRecipe,
        conversationHistory: [ChatTurnDTO] = [],
        userIntent: String,
        enableThinking: Bool = true
    ) async throws -> ColorRecipe {
        try await refineColorRecipe(
            currentRecipe: currentRecipe,
            conversationHistory: conversationHistory,
            userIntent: userIntent,
            enableThinking: enableThinking
        )
    }

    func selectBestBurstShot(images: [Data]) async throws -> BurstSelectionResult {
        try await selectBestBurstShot(images: images, userIntent: nil)
    }
}

// MARK: - Actor-Based DeepSeek Client

/// Direct client to DeepSeek V4.1 Flash (`/chat/completions`) with per-mode thinking control,
/// aspect-preserving image downscaling, resilient JSON recovery, and injectable `URLSession`.
public actor DeepSeekClient: DeepSeekClientProtocol {
    private let session: URLSession
    internal var configuration: DeepSeekConfiguration
    private var staticAPIKey: String?
    private let apiKeyProvider: (@Sendable () async -> String?)?

    /// Token usage from the most recent completed response (for diagnostics/telemetry).
    public private(set) var lastUsage: DeepSeekChatResponse.Usage?
    /// Optional reasoning chain returned by the model when `thinking` was enabled.
    public private(set) var lastReasoningContent: String?
    /// Model name that succeeded on the most recent request (after any fallback resolution).
    public private(set) var lastModelUsed: String?
    /// End-to-end HTTP latency in milliseconds of the most recent completed request.
    public private(set) var lastLatencyMs: Int = 0
    /// Per-host winning fallback model cache (e.g., `qwen3-vl-plus` -> `qwen-vl-max`).
    private var cachedWorkingModelByHost: [String: String] = [:]

    public init(
        apiKey: String?,
        configuration: DeepSeekConfiguration = DeepSeekConfiguration(),
        session: URLSession = .shared
    ) {
        self.staticAPIKey = apiKey
        self.apiKeyProvider = nil
        self.configuration = configuration
        self.session = session
    }

    public init(
        secretStore: any SecretStoreProtocol,
        configuration: DeepSeekConfiguration = DeepSeekConfiguration(),
        session: URLSession = .shared
    ) {
        self.staticAPIKey = nil
        self.apiKeyProvider = {
            try? secretStore.readDeepSeekAPIKey()
        }
        self.configuration = configuration
        self.session = session
    }

    public init(
        apiKeyProvider: @escaping @Sendable () async -> String?,
        configuration: DeepSeekConfiguration = DeepSeekConfiguration(),
        session: URLSession = .shared
    ) {
        self.staticAPIKey = nil
        self.apiKeyProvider = apiKeyProvider
        self.configuration = configuration
        self.session = session
    }

    public func currentConfiguration() -> DeepSeekConfiguration {
        configuration
    }

    public func updateConfiguration(_ newConfiguration: DeepSeekConfiguration) {
        self.configuration = newConfiguration
        self.cachedWorkingModelByHost.removeAll()
    }

    public func updateAPIKey(_ newAPIKey: String?) {
        self.staticAPIKey = newAPIKey
    }


    // MARK: - V4.0 Continuous Vision + Tool-Calling Agent Step

    public func runAgentToolStep(
        messages: [AgentWireMessage],
        tools: [AgentToolDefinition],
        enableThinking: Bool,
        maxTokens: Int
    ) async throws -> AgentModelTurn {
        try checkCancellation()

        guard !messages.isEmpty else {
            throw DeepSeekError.invalidRequest("Agent conversation must not be empty.")
        }

        let thinking: DeepSeekThinkingConfig? = configuration.omitThinkingPayload
            ? nil
            : (enableThinking ? .enabled(effort: configuration.darkroomReasoningEffort) : .disabled)
        let wireMessages = AgentWireMessage.sanitizedForWireRequest(
            messages,
            stripAllReasoning: configuration.omitThinkingPayload || !enableThinking
        )
        let clampedMaxTokens = min(max(maxTokens, 64), 8192)
        let temperature: Double? = (thinking?.type == .enabled) ? nil : 0.3

        let (responseData, modelUsed, latencyMs) = try await performChatRequestWithFallback(
            primaryModel: configuration.model,
            timeout: configuration.agentTimeout
        ) { candidateModel, enableThinkingOverride in
            let requestPayload = AgentChatRequest(
                model: candidateModel,
                messages: wireMessages,
                tools: tools,
                thinking: thinking,
                temperature: temperature,
                maxTokens: clampedMaxTokens,
                enableThinking: enableThinkingOverride
            )
            do {
                return try JSONEncoder().encode(requestPayload)
            } catch {
                throw DeepSeekError.invalidRequest("Failed to encode agent request: \(error.localizedDescription)")
            }
        }

        let response: AgentChatResponse
        do {
            response = try JSONDecoder().decode(AgentChatResponse.self, from: responseData)
        } catch {
            let rawText = String(data: responseData, encoding: .utf8) ?? "<binary>"
            throw DeepSeekError.decodingFailed(
                rawContent: rawText,
                reason: "Invalid agent chat completion envelope: \(error.localizedDescription)"
            )
        }

        self.lastUsage = response.usage
        self.lastModelUsed = modelUsed
        self.lastLatencyMs = latencyMs
        guard let choice = response.choices.first else {
            throw DeepSeekError.emptyResponse
        }
        self.lastReasoningContent = choice.message.reasoningContent

        let validCalls = (choice.message.toolCalls ?? []).filter {
            !$0.function.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let turn = AgentModelTurn(
            assistantText: choice.message.content,
            reasoningContent: choice.message.reasoningContent,
            toolCalls: validCalls,
            finishReason: choice.finishReason,
            usage: response.usage
        )
        guard turn.assistantText != nil || !turn.toolCalls.isEmpty else {
            throw DeepSeekError.emptyResponse
        }
        let toolNames = validCalls.map(\.name).joined(separator: ",")
        FuguangLog.info(
            "AgentStep(\(modelUsed)) OK in \(latencyMs)ms (tools: [\(toolNames.isEmpty ? "none" : toolNames)], msgs: \(wireMessages.count))",
            category: .network
        )
        return turn
    }

    // MARK: - Connectivity Checks

    /// Probes real `/chat/completions` + `tools` Function-Calling acceptance with fallback resolution
    /// (`qwen3-vl-plus` -> `qwen-vl-max` -> `qwen3.8-max`) and returns exact winning model + latency in ms (`V6.0`).
    public func probeMultimodalAgentConnection(timeoutSeconds: Double = 8.0) async throws -> (model: String, latencyMs: Int) {
        try checkCancellation()
        let thinking: DeepSeekThinkingConfig? = configuration.omitThinkingPayload ? nil : .disabled
        let probeTools = [AgentPromptBuilder.toolDefinition(for: .observeScene)]
        let clampedTimeout = min(max(timeoutSeconds, 1.0), 30.0)

        let (responseData, modelUsed, latencyMs) = try await performChatRequestWithFallback(
            primaryModel: configuration.model,
            timeout: clampedTimeout
        ) { candidateModel, enableThinkingOverride in
            let payload = AgentChatRequest(
                model: candidateModel,
                messages: [
                    .system("Reply briefly with ok."),
                    .user("ping")
                ],
                tools: probeTools,
                thinking: thinking,
                temperature: 0.0,
                maxTokens: 32,
                enableThinking: enableThinkingOverride
            )
            do {
                return try JSONEncoder().encode(payload)
            } catch {
                throw DeepSeekError.invalidRequest("Failed to encode probe request: \(error.localizedDescription)")
            }
        }

        let response: AgentChatResponse
        do {
            response = try JSONDecoder().decode(AgentChatResponse.self, from: responseData)
        } catch {
            let rawText = String(data: responseData, encoding: .utf8) ?? "<binary>"
            throw DeepSeekError.decodingFailed(
                rawContent: rawText,
                reason: "Invalid agent probe envelope: \(error.localizedDescription)"
            )
        }
        guard response.choices.first != nil else { throw DeepSeekError.emptyResponse }
        self.lastModelUsed = modelUsed
        self.lastLatencyMs = latencyMs
        FuguangLog.info("Multimodal agent probe(\(modelUsed)) OK in \(latencyMs)ms", category: .network)
        return (model: modelUsed, latencyMs: latencyMs)
    }

    public func testConnection() async throws -> Bool {
        try checkCancellation()

        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: [
                .system("Return only the JSON object {\"ok\": true}."),
                .user("ping")
            ],
            thinking: .disabled,
            temperature: 0.0,
            maxTokens: 32,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.connectionTestTimeout
        )
        _ = try JSONSanitizer.extractJSONObjectData(from: rawContent)
        return true
    }

    // MARK: - Network Transport & Decoding Helpers

    private func resolveAPIKey() async throws -> String {
        let candidate: String?
        if let staticAPIKey, !staticAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidate = staticAPIKey
        } else if let apiKeyProvider {
            candidate = await apiKeyProvider()
        } else {
            candidate = staticAPIKey
        }

        guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            throw DeepSeekError.missingAPIKey
        }
        return trimmed
    }

    internal func encodeImage(
        _ imageData: Data,
        preset: ImageEncodingPreset,
        allowJPEGPassthrough: Bool = false
    ) throws -> EncodedImageResult {
        do {
            if allowJPEGPassthrough {
                return try ImageEncoder.encodeOrPassthroughJPEG(imageData: imageData, preset: preset)
            }
            return try ImageEncoder.encode(imageData: imageData, preset: preset)
        } catch {
            throw DeepSeekError.imageEncodingFailed(error.localizedDescription)
        }
    }

    internal func executeChatCompletion(
        _ payload: DeepSeekChatRequest,
        timeout: TimeInterval
    ) async throws -> String {
        let effectiveThinking: DeepSeekThinkingConfig? = configuration.omitThinkingPayload ? nil : payload.thinking
        let (data, modelUsed, latencyMs) = try await performChatRequestWithFallback(
            primaryModel: payload.model,
            timeout: timeout
        ) { candidateModel, enableThinkingOverride in
            let effectivePayload = DeepSeekChatRequest(
                model: candidateModel,
                messages: payload.messages,
                thinking: effectiveThinking,
                temperature: payload.temperature,
                maxTokens: payload.maxTokens,
                responseFormat: payload.responseFormat,
                stream: payload.stream,
                enableThinking: enableThinkingOverride ?? payload.enableThinking
            )
            do {
                return try JSONEncoder().encode(effectivePayload)
            } catch {
                throw DeepSeekError.invalidRequest("Failed to encode chat request: \(error.localizedDescription)")
            }
        }

        let chatResponse: DeepSeekChatResponse
        do {
            chatResponse = try JSONDecoder().decode(DeepSeekChatResponse.self, from: data)
        } catch {
            let rawText = String(data: data, encoding: .utf8) ?? "<binary>"
            throw DeepSeekError.decodingFailed(
                rawContent: rawText,
                reason: "Invalid chat completion envelope: \(error.localizedDescription)"
            )
        }

        self.lastUsage = chatResponse.usage
        self.lastModelUsed = modelUsed
        self.lastLatencyMs = latencyMs
        self.lastReasoningContent = chatResponse.choices.first?.message.reasoningContent

        guard let content = chatResponse.choices.first?.message.content,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DeepSeekError.emptyResponse
        }
        return content
    }

    private func candidateModels(for hostKey: String, primary: String) -> [String] {
        var ordered: [String] = []
        let rawList: [String?] = [cachedWorkingModelByHost[hostKey], primary] + configuration.fallbackModels.map { Optional($0) }
        for item in rawList {
            guard let name = item?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty,
                  !ordered.contains(name) else { continue }
            ordered.append(name)
        }
        return ordered.isEmpty ? [primary] : ordered
    }

    /// Executes `/chat/completions` across configured fallback models under a shared wall-clock deadline,
    /// retrying a model without `enable_thinking` on HTTP 400, falling back on HTTP 403/404, and caching the winner.
    private func performChatRequestWithFallback(
        primaryModel: String,
        timeout: TimeInterval,
        buildBody: (String, Bool?) throws -> Data
    ) async throws -> (data: Data, modelUsed: String, latencyMs: Int) {
        let endpointURL = try configuration.chatCompletionsURL()
        let hostKey = endpointURL.host ?? "custom"
        let models = candidateModels(for: hostKey, primary: primaryModel)
        let thinkingAttempts: [Bool?] = configuration.enableThinkingOverride != nil
            ? [configuration.enableThinkingOverride, nil]
            : [nil]
        let deadline = Date().addingTimeInterval(max(timeout, 1.0))

        var lastError: Error?
        for (modelIdx, candidateModel) in models.enumerated() {
            for enableThinkingAttempt in thinkingAttempts {
                try checkCancellation()
                let remaining = deadline.timeIntervalSinceNow
                guard remaining > 0.5 else {
                    throw DeepSeekError.timeout
                }
                let bodyData = try buildBody(candidateModel, enableThinkingAttempt)
                let attemptStart = Date()
                do {
                    let data = try await performChatRequest(bodyData: bodyData, timeout: max(1.0, remaining))
                    let latencyMs = max(1, Int(Date().timeIntervalSince(attemptStart) * 1000.0))
                    if !configuration.fallbackModels.isEmpty {
                        cachedWorkingModelByHost[hostKey] = candidateModel
                    }
                    return (data, candidateModel, latencyMs)
                } catch let err as DeepSeekError {
                    lastError = err
                    switch err {
                    case .httpError(let statusCode, let message) where statusCode == 400 && enableThinkingAttempt != nil:
                        let lower = (message ?? "").lowercased()
                        if lower.contains("enable_thinking") || lower.contains("unknown") || lower.contains("invalid") {
                            FuguangLog.warning("Model \(candidateModel) rejected enable_thinking (HTTP 400); retrying without it", category: .network)
                            continue
                        }
                        if modelIdx + 1 < models.count {
                            FuguangLog.warning("Model \(candidateModel) HTTP 400; trying fallback model", category: .network)
                            break
                        }
                        throw err
                    case .forbidden where modelIdx + 1 < models.count:
                        FuguangLog.warning("Model \(candidateModel) HTTP 403 (unactivated); trying fallback model", category: .network)
                        break
                    case .httpError(let statusCode, _) where (statusCode == 404 || statusCode == 400) && modelIdx + 1 < models.count:
                        FuguangLog.warning("Model \(candidateModel) HTTP \(statusCode); trying fallback model", category: .network)
                        break
                    default:
                        throw err
                    }
                    break
                }
            }
        }
        throw lastError ?? DeepSeekError.emptyResponse
    }

    /// Shared authenticated `/chat/completions` POST transport with structured error mapping.
    private func performChatRequest(bodyData: Data, timeout: TimeInterval) async throws -> Data {
        let apiKey = try await resolveAPIKey()
        let endpointURL = try configuration.chatCompletionsURL()

        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = timeout
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        urlRequest.httpBody = bodyData

        let startedAt = Date()
        let hostLabel = endpointURL.host ?? "custom"
        let data: Data
        let response: URLResponse
        do {
            try checkCancellation()
            (data, response) = try await session.data(for: urlRequest)
            try checkCancellation()
        } catch let error as DeepSeekError {
            throw error
        } catch is CancellationError {
            FuguangLog.debug("DeepSeek request cancelled (\(hostLabel))", category: .network)
            throw DeepSeekError.cancelled
        } catch let urlError as URLError {
            switch urlError.code {
            case .cancelled:
                FuguangLog.debug("DeepSeek URL request cancelled (\(hostLabel))", category: .network)
                throw DeepSeekError.cancelled
            case .timedOut:
                FuguangLog.warning(
                    "DeepSeek request timed out after \(String(format: "%.1fs", timeout)) (\(hostLabel))",
                    category: .network
                )
                throw DeepSeekError.timeout
            default:
                FuguangLog.error("DeepSeek network error (\(hostLabel))", error: urlError, category: .network)
                throw DeepSeekError.networkError(urlError.localizedDescription)
            }
        } catch {
            FuguangLog.error("DeepSeek transport error (\(hostLabel))", error: error, category: .network)
            throw DeepSeekError.networkError(error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            FuguangLog.error("DeepSeek received non-HTTP response (\(hostLabel))", category: .network)
            throw DeepSeekError.networkError("Received non-HTTP response.")
        }

        let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        guard (200...299).contains(httpResponse.statusCode) else {
            FuguangLog.warning(
                "DeepSeek HTTP \(httpResponse.statusCode) (\(elapsedMs)ms, req: \(bodyData.count)B, resp: \(data.count)B)",
                category: .network
            )
            throw mapHTTPError(statusCode: httpResponse.statusCode, headers: httpResponse.allHeaderFields, body: data)
        }
        FuguangLog.debug(
            "DeepSeek HTTP \(httpResponse.statusCode) OK (\(elapsedMs)ms, req: \(bodyData.count)B, resp: \(data.count)B)",
            category: .network
        )
        return data
    }

    private func mapHTTPError(
        statusCode: Int,
        headers: [AnyHashable: Any],
        body: Data
    ) -> DeepSeekError {
        let envelopeMessage: String? = {
            if let envelope = try? JSONDecoder().decode(DeepSeekAPIErrorEnvelope.self, from: body),
               let message = envelope.error?.message?.trimmingCharacters(in: .whitespacesAndNewlines),
               !message.isEmpty {
                return message
            }
            if let raw = String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                return String(raw.prefix(240))
            }
            return nil
        }()

        switch statusCode {
        case 401:
            return .unauthorized(message: envelopeMessage)
        case 403:
            return .forbidden(message: envelopeMessage)
        case 429:
            let retryAfter = extractRetryAfter(from: headers)
            return .rateLimited(retryAfterSeconds: retryAfter, message: envelopeMessage)
        case 500...599:
            return .serverError(statusCode: statusCode, message: envelopeMessage)
        default:
            return .httpError(statusCode: statusCode, message: envelopeMessage)
        }
    }

    private func extractRetryAfter(from headers: [AnyHashable: Any]) -> Double? {
        for (key, value) in headers {
            if let keyString = key as? String, keyString.lowercased() == "retry-after" {
                if let strVal = value as? String,
                   let seconds = Double(strVal.trimmingCharacters(in: .whitespacesAndNewlines)),
                   seconds >= 0 {
                    return seconds
                }
                if let numVal = value as? NSNumber {
                    return max(0, numVal.doubleValue)
                }
            }
        }
        return nil
    }

    internal static func sanitizeLUTID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        if PromptBuilder.builtInLUTIDs.contains(trimmed)
            || (trimmed.hasPrefix("dna_") && trimmed.count > 4) {
            return trimmed
        }
        return nil
    }

    internal func decodeSanitizedJSON<T: Decodable>(_ type: T.Type, from rawContent: String) throws -> T {
        let sanitizedData: Data
        do {
            sanitizedData = try JSONSanitizer.extractJSONObjectData(from: rawContent)
        } catch {
            throw DeepSeekError.invalidJSON(rawContent: rawContent, reason: error.localizedDescription)
        }

        do {
            return try JSONDecoder().decode(T.self, from: sanitizedData)
        } catch {
            throw DeepSeekError.decodingFailed(rawContent: rawContent, reason: error.localizedDescription)
        }
    }

    internal func checkCancellation() throws {
        if Task.isCancelled {
            throw DeepSeekError.cancelled
        }
    }
}
