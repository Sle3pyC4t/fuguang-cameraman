@preconcurrency import Foundation

// MARK: - Dual-Brain Vision Critic Models

/// Deterministic camera/lighting adjustment recommended by the flagship Vision Critic (`qwen3.8-max`).
public struct AutoCameraFix: Codable, Equatable, Sendable {
    public var zoomFactor: Double?
    public var evBias: Double?
    public var filmLUTID: String?
    public var studioLightMode: StudioLightMode?
    public var studioLightWarmth: StudioLightWarmth?
    public var studioLightIntensity: Double?

    public init(
        zoomFactor: Double? = nil,
        evBias: Double? = nil,
        filmLUTID: String? = nil,
        studioLightMode: StudioLightMode? = nil,
        studioLightWarmth: StudioLightWarmth? = nil,
        studioLightIntensity: Double? = nil
    ) {
        self.zoomFactor = zoomFactor
        self.evBias = evBias
        self.filmLUTID = filmLUTID
        self.studioLightMode = studioLightMode
        self.studioLightWarmth = studioLightWarmth
        self.studioLightIntensity = studioLightIntensity
    }

    public var isEmpty: Bool {
        zoomFactor == nil && evBias == nil && filmLUTID == nil && studioLightMode == nil
    }
}

/// Structured Turn-1 scene diagnosis produced by `qwen3.8-max` before the Realtime voice speaks.
public struct OpeningSceneDiagnosis: Codable, Equatable, Sendable {
    public var fatalIssues: [String]
    public var autoCameraFix: AutoCameraFix
    public var openingCue: String
    public var modelUsed: String

    public init(
        fatalIssues: [String],
        autoCameraFix: AutoCameraFix = AutoCameraFix(),
        openingCue: String,
        modelUsed: String = QwenRealtimeConfiguration.defaultVisionCriticModel
    ) {
        self.fatalIssues = fatalIssues
        self.autoCameraFix = autoCameraFix
        self.openingCue = openingCue
        self.modelUsed = modelUsed
    }
}

/// Objective post-capture critique of a real 1024px photo by `qwen3.8-max`.
public struct ShotCriticVerdict: Codable, Equatable, Sendable {
    public var passed: Bool
    /// Honest 1...10 quality score.
    public var score: Int
    /// Plain-Chinese honest summary (<= 22 chars).
    public var honestSummary: String
    public var flaws: [String]
    public var nextCameraUpgrade: AutoCameraFix?
    public var nextCue: String?
    public var modelUsed: String

    public init(
        passed: Bool,
        score: Int,
        honestSummary: String,
        flaws: [String] = [],
        nextCameraUpgrade: AutoCameraFix? = nil,
        nextCue: String? = nil,
        modelUsed: String = QwenRealtimeConfiguration.defaultVisionCriticModel
    ) {
        self.passed = passed
        self.score = min(max(score, 1), 10)
        self.honestSummary = honestSummary
        self.flaws = flaws
        self.nextCameraUpgrade = nextCameraUpgrade
        self.nextCue = nextCue
        self.modelUsed = modelUsed
    }
}

// MARK: - Injectable Vision Critic Protocol

public protocol QwenVisionCriticProtocol: Sendable {
    func diagnoseOpeningScene(
        jpegData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        isFrontCamera: Bool,
        role: ShootingRole,
        policy: EnvironmentPolicy,
        configuration: QwenRealtimeConfiguration,
        apiKey: String
    ) async -> OpeningSceneDiagnosis?

    func critiqueCapturedShot(
        jpegData: Data,
        shotIndex: Int,
        previousIssues: [String],
        isFrontCamera: Bool,
        capabilities: CameraCapabilityProfile,
        configuration: QwenRealtimeConfiguration,
        apiKey: String
    ) async -> ShotCriticVerdict?
}

// MARK: - Bailian Flagship Vision Critic Client (`qwen3.8-max` + Fallback Chain)

/// Dual-brain flagship Vision Critic calling Alibaba Cloud Bailian's OpenAI-compatible HTTPS endpoint
/// (`https://{workspaceID}.{regionHost}/compatible-mode/v1/chat/completions`) using the SAME Bailian API key.
/// Automatically falls back through `[configuration.visionCriticModel, "qwen3-vl-plus", "qwen-vl-max"]`,
/// caches the working model per host, and always fails open (`nil`) so realtime shooting never stalls.
public actor QwenVisionCriticClient: QwenVisionCriticProtocol {
    private let session: URLSession
    private let timeoutSeconds: Double
    private var cachedWorkingModelByHost: [String: String] = [:]

    public init(session: URLSession = .shared, timeoutSeconds: Double = 5.5) {
        self.session = session
        self.timeoutSeconds = min(max(timeoutSeconds, 1.0), 15.0)
    }

    public func diagnoseOpeningScene(
        jpegData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        isFrontCamera: Bool,
        role: ShootingRole,
        policy: EnvironmentPolicy,
        configuration: QwenRealtimeConfiguration,
        apiKey: String
    ) async -> OpeningSceneDiagnosis? {
        guard !jpegData.isEmpty else { return nil }
        let stops = capabilities.availableZoomFactors.map { String(format: "%.1f", $0) }.joined(separator: ",")
        let systemPrompt = """
        你是顶级商业人像摄影视觉审核官，必须冷静、毒舌、绝对诚实，只返回严格 JSON。
        绝不编造画面中不存在的笑容或光影！重点排查：
        1. 头顶刺眼白色吸顶灯/LED光源入镜；
        2. 上方 >35% 是空天花板或低机位仰拍下巴鼻孔；
        3. 杂乱床铺/被子/大面积椅背扶手/电线抢镜；
        4. 画面发暗发灰或冷白扁平光。
        返回 JSON Schema：
        {
          "fatal_issues": ["简短中文硬伤，最多3条"],
          "auto_camera_fix": {
            "zoom_factor": number|null,
            "ev_bias": number|null,
            "film_lut_id": "kodak_portra_400"|"fuji_classic_chrome"|"ricoh_positive"|"leica_monochrom"|null,
            "studio_light_mode": "off"|"screenRing"|"rearTorch"|null,
            "studio_light_warmth": "warm"|"neutral"|"cool"|null,
            "studio_light_intensity": number|null
          },
          "opening_cue": "给用户的1句极简大白话动作指导，严格<=14字，禁止摄影术语"
        }
        """
        let userText = """
        镜头：\(isFrontCamera ? "前置" : "后置")，形态：\(role.rawValue)，环境：\(policy.rawValue)，可用变焦：[\(stops)]，当前亮度：\(String(format: "%.2f", telemetry.meanLuma))，高光溢出：\(String(format: "%.1f%%", telemetry.highlightClipPct))。
        请立刻诊断首帧致命硬伤并给出最有效的相机预设修复与 <=14 字开场动作。
        """

        guard let (rawJSON, modelUsed) = await performVisionCall(
            systemPrompt: systemPrompt,
            userText: userText,
            jpegData: jpegData,
            preset: .viewfinder,
            configuration: configuration,
            apiKey: apiKey,
            budgetSeconds: min(timeoutSeconds, 3.0)
        ) else { return nil }

        guard let parsed = decodeJSONValue(from: rawJSON) else { return nil }
        let issues = (parsed["fatal_issues"]?.arrayValue ?? [])
            .compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(3)
            .map { AgentPromptBuilder.sanitizeSpokenCopy($0) }
        let fix = parseAutoCameraFix(parsed["auto_camera_fix"], capabilities: capabilities, isFrontCamera: isFrontCamera)
        let rawCue = parsed["opening_cue"]?.stringValue ?? ""
        let cleanCue = String(AgentPromptBuilder.sanitizeSpokenCopy(rawCue).prefix(14))
        return OpeningSceneDiagnosis(
            fatalIssues: Array(issues),
            autoCameraFix: fix,
            openingCue: cleanCue,
            modelUsed: modelUsed
        )
    }

    public func critiqueCapturedShot(
        jpegData: Data,
        shotIndex: Int,
        previousIssues: [String],
        isFrontCamera: Bool,
        capabilities: CameraCapabilityProfile,
        configuration: QwenRealtimeConfiguration,
        apiKey: String
    ) async -> ShotCriticVerdict? {
        guard !jpegData.isEmpty else { return nil }
        let stops = capabilities.availableZoomFactors.map { String(format: "%.1f", $0) }.joined(separator: ",")
        let systemPrompt = """
        你是绝对诚实的商业时尚人像审片官，只返回严格 JSON。
        核心铁律：
        - 严格核查真实表情：如果人物面无表情/严肃/发呆/手扶额头像头疼，严禁夸「笑容温暖」「表情松弛」！
        - 严格核查真实穿帮：刺眼白色吸顶灯、>35% 空天花板、杂乱被子床铺、巨型椅背扶手遮挡、闭眼、模糊、镜片反光必须如实指出。
        - 如果问题明显，果断判 passed=false 并给出明确的下一张升级参数（切 2.0x / 压 ev_bias / 换胶片或补光）。
        返回 JSON Schema：
        {
          "passed": true|false,
          "score": 1到10整数,
          "honest_summary": "客观大白话总结，严格<=22字，禁止术语与假夸",
          "flaws": ["真实瑕疵，最多3条"],
          "next_camera_upgrade": {
            "zoom_factor": number|null,
            "ev_bias": number|null,
            "film_lut_id": "kodak_portra_400"|"fuji_classic_chrome"|"ricoh_positive"|"leica_monochrom"|null,
            "studio_light_mode": "off"|"screenRing"|"rearTorch"|null,
            "studio_light_warmth": "warm"|"neutral"|"cool"|null,
            "studio_light_intensity": number|null
          },
          "next_cue": "下一张的1句极简动作升级，严格<=14字，禁止术语"
        }
        """
        let priorNote = previousIssues.isEmpty ? "无" : previousIssues.joined(separator: "；")
        let userText = """
        这是第 \(shotIndex) 张实拍高清成片。镜头：\(isFrontCamera ? "前置" : "后置")，可用变焦：[\(stops)]，此前提醒过的问题：\(priorNote)。
        请严格客观审片并给出下一张肉眼可见的升级参数。
        """

        guard let (rawJSON, modelUsed) = await performVisionCall(
            systemPrompt: systemPrompt,
            userText: userText,
            jpegData: jpegData,
            preset: .darkroom,
            configuration: configuration,
            apiKey: apiKey,
            budgetSeconds: min(timeoutSeconds, 5.0)
        ) else { return nil }

        guard let parsed = decodeJSONValue(from: rawJSON) else { return nil }
        let passed = parsed["passed"]?.boolValue ?? false
        let score = min(max(parsed["score"]?.intValue ?? (passed ? 7 : 4), 1), 10)
        let summaryRaw = parsed["honest_summary"]?.stringValue ?? (passed ? "光线清晰，画面干净" : "背景或表情还能更好")
        let summary = String(AgentPromptBuilder.sanitizeSpokenCopy(summaryRaw).prefix(22))
        let flaws = (parsed["flaws"]?.arrayValue ?? [])
            .compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(3)
            .map { AgentPromptBuilder.sanitizeSpokenCopy($0) }
        let upgrade = parseAutoCameraFix(parsed["next_camera_upgrade"], capabilities: capabilities, isFrontCamera: isFrontCamera)
        let nextCueRaw = parsed["next_cue"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let nextCue = nextCueRaw.isEmpty ? nil : String(AgentPromptBuilder.sanitizeSpokenCopy(nextCueRaw).prefix(14))

        return ShotCriticVerdict(
            passed: passed,
            score: score,
            honestSummary: summary,
            flaws: Array(flaws),
            nextCameraUpgrade: upgrade.isEmpty ? nil : upgrade,
            nextCue: nextCue,
            modelUsed: modelUsed
        )
    }

    // MARK: - HTTP Transport & Model Fallback Chain

    private func performVisionCall(
        systemPrompt: String,
        userText: String,
        jpegData: Data,
        preset: ImageEncodingPreset,
        configuration: QwenRealtimeConfiguration,
        apiKey: String,
        budgetSeconds: Double
    ) async -> (content: String, model: String)? {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty,
              let endpointURL = try? configuration.resolveCompatibleChatCompletionsURL() else {
            return nil
        }

        let dataURI: String
        if let encoded = try? ImageEncoder.encodeOrPassthroughJPEG(imageData: jpegData, preset: preset) {
            dataURI = encoded.dataURI
        } else {
            dataURI = "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
        }

        let hostKey = endpointURL.host ?? "custom"
        let models = candidateModels(preferred: configuration.visionCriticModel, cached: cachedWorkingModelByHost[hostKey])
        let clampedBudget = max(budgetSeconds, 0.8)
        let overallDeadline = Date().addingTimeInterval(clampedBudget)

        for model in models {
            guard !Task.isCancelled else { return nil }
            let remaining = overallDeadline.timeIntervalSinceNow
            guard remaining > 0.3 else {
                FuguangLog.warning("VisionCritic hit overall \(String(format: "%.1fs", clampedBudget)) budget; failing open", category: .network)
                return nil
            }
            let payload = DeepSeekChatRequest(
                model: model,
                messages: [
                    .system(systemPrompt),
                    .user(parts: [
                        .text(userText),
                        .imageURL(DeepSeekImageURL(url: dataURI, detail: preset.detail))
                    ])
                ],
                thinking: nil,
                temperature: 0.2,
                maxTokens: 450,
                responseFormat: .jsonObject
            )

            guard let bodyData = try? JSONEncoder().encode(payload) else { return nil }
            var request = URLRequest(url: endpointURL)
            request.httpMethod = "POST"
            request.timeoutInterval = max(0.8, remaining)
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = bodyData

            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { continue }
                if (200...299).contains(http.statusCode) {
                    if let chatResp = try? JSONDecoder().decode(DeepSeekChatResponse.self, from: data),
                       let content = chatResp.choices.first?.message.content,
                       !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        cachedWorkingModelByHost[hostKey] = model
                        FuguangLog.info("VisionCritic(\(model)) succeeded (\(data.count)B)", category: .network)
                        return (content, model)
                    }
                    continue
                }

                // Auth/rate-limit failure won't succeed on another model — fail open immediately.
                if http.statusCode == 401 || http.statusCode == 403 || http.statusCode == 429 {
                    FuguangLog.warning("VisionCritic HTTP \(http.statusCode) on \(model); failing open", category: .network)
                    return nil
                }
                FuguangLog.warning("VisionCritic HTTP \(http.statusCode) on \(model); trying fallback model", category: .network)
            } catch {
                FuguangLog.warning("VisionCritic(\(model)) transport failed; failing open", error: error, category: .network)
                return nil
            }
        }
        return nil
    }

    private func candidateModels(preferred: String, cached: String?) -> [String] {
        var ordered: [String] = []
        let rawList = [cached, preferred] + QwenRealtimeConfiguration.visionCriticFallbackModels.map { Optional($0) }
        for item in rawList {
            guard let name = item?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty,
                  !ordered.contains(name) else { continue }
            ordered.append(name)
        }
        return ordered
    }

    private func decodeJSONValue(from rawContent: String) -> AgentJSONValue? {
        guard let sanitized = try? JSONSanitizer.extractJSONObjectData(from: rawContent),
              let decoded = try? JSONDecoder().decode(AgentJSONValue.self, from: sanitized) else {
            return nil
        }
        return decoded
    }

    private func parseAutoCameraFix(
        _ value: AgentJSONValue?,
        capabilities: CameraCapabilityProfile,
        isFrontCamera: Bool
    ) -> AutoCameraFix {
        guard let obj = value?.objectValue else { return AutoCameraFix() }
        let rawZoom = obj["zoom_factor"]?.doubleValue.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let snappedZoom = rawZoom.flatMap { requested in
            capabilities.availableZoomFactors.min(by: { abs($0 - requested) < abs($1 - requested) })
        }
        let clampedEV = obj["ev_bias"]?.doubleValue.map { min(max($0, -1.5), 1.0) }
        let rawLUT = obj["film_lut_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validLUT: String? = rawLUT.flatMap { id in
            PromptBuilder.builtInLUTIDs.contains(id) ? id : nil
        }
        let rawLight = obj["studio_light_mode"]?.stringValue.flatMap { Self.decodeTolerant(StudioLightMode.self, from: $0) }
        let resolvedLight: StudioLightMode? = rawLight.map { mode in
            (mode == .rearTorch && isFrontCamera) ? .screenRing : mode
        }
        let warmth = obj["studio_light_warmth"]?.stringValue.flatMap { Self.decodeTolerant(StudioLightWarmth.self, from: $0) }
        let intensity = obj["studio_light_intensity"]?.doubleValue.map { min(max($0, 0.2), 1.0) }

        return AutoCameraFix(
            zoomFactor: snappedZoom,
            evBias: clampedEV,
            filmLUTID: validLUT,
            studioLightMode: resolvedLight,
            studioLightWarmth: warmth,
            studioLightIntensity: intensity
        )
    }

    private static func decodeTolerant<T: Decodable>(_ type: T.Type, from raw: String) -> T? {
        guard let data = try? JSONEncoder().encode(raw) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
