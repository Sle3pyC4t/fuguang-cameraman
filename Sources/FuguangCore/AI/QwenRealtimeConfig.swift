import Foundation

// MARK: - AgentBrainProvider

/// Selects which multimodal AI backend drives the embodied autonomous cameraman session.
public enum AgentBrainProvider: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    /// Alibaba Cloud Bailian `qwen3.8-omni-flash-realtime` full-duplex audio + video + tool-calling WebSocket.
    case qwenOmniRealtime = "qwen_omni_realtime"
    /// DeepSeek V4.1 Flash turn-based vision + tool-calling + local TTS/STT pipeline.
    case deepseekFlash = "deepseek_flash"

    public var displayName: String {
        switch self {
        case .qwenOmniRealtime: return "通义 Qwen-Omni 实时"
        case .deepseekFlash: return "DeepSeek V4.1 Flash"
        }
    }

    public var shortLabel: String {
        switch self {
        case .qwenOmniRealtime: return "通义实时"
        case .deepseekFlash: return "DeepSeek"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self))?
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch raw {
        case "deepseek_flash", "deepseek", "deepseekflash":
            self = .deepseekFlash
        default:
            self = .qwenOmniRealtime
        }
    }
}

// MARK: - QwenRegion

/// Regional Bailian dedicated-workspace WebSocket endpoints for `qwen3.8-omni-flash-realtime`.
public enum QwenRegion: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case beijing = "beijing"
    case singapore = "singapore"
    case custom = "custom"

    public var displayName: String {
        switch self {
        case .beijing: return "北京（中国大陆）"
        case .singapore: return "新加坡（国际）"
        case .custom: return "自定义 WSS"
        }
    }

    public var hostSuffix: String? {
        switch self {
        case .beijing: return "cn-beijing.maas.aliyuncs.com"
        case .singapore: return "ap-southeast-1.maas.aliyuncs.com"
        case .custom: return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self))?
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch raw {
        case "singapore", "sg", "ap-southeast-1":
            self = .singapore
        case "custom", "wss":
            self = .custom
        default:
            self = .beijing
        }
    }
}

// MARK: - QwenRealtimeError

/// Typed errors for Bailian `qwen3.8-omni-flash-realtime` configuration, encoding, and WebSocket transport.
public enum QwenRealtimeError: Error, LocalizedError, Equatable, Sendable {
    case missingAPIKey
    case missingWorkspaceID
    case invalidWorkspaceID(String)
    case invalidWebSocketURL(String)
    case insecureWebSocketScheme(String)
    case imagePayloadTooLarge(base64Bytes: Int, maxBytes: Int)
    case encodingFailed(String)
    case connectionTimeout
    case serverError(code: String?, message: String)
    case transportClosed(reason: String?)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "请先在设置中填写阿里云百炼 API Key。"
        case .missingWorkspaceID:
            return "请先填写阿里云百炼业务空间 ID（例如 llm-xxxxxxxx）。"
        case .invalidWorkspaceID(let raw):
            return "业务空间 ID 格式无效（仅允许字母、数字与短横线）：\(raw.prefix(24))"
        case .invalidWebSocketURL(let raw):
            return "实时连接地址无效：\(FuguangLog.redactSecrets(String(raw.prefix(48))))"
        case .insecureWebSocketScheme(let scheme):
            return "实时连接必须使用加密 wss:// 协议（当前为 \(scheme)）。"
        case .imagePayloadTooLarge(let actual, let maxBytes):
            return "实时视频帧超出上限（\(actual) / \(maxBytes) 字节）。"
        case .encodingFailed(let reason):
            return "实时消息编码失败：\(reason)"
        case .connectionTimeout:
            return "连接通义实时服务超时，请检查网络、业务空间 ID 与地域设置。"
        case .serverError(let code, let message):
            let safeMessage = FuguangLog.redactSecrets(message)
            if let code, !code.isEmpty {
                return "通义实时服务报错（\(code)）：\(safeMessage)"
            }
            return "通义实时服务报错：\(safeMessage)"
        case .transportClosed(let reason):
            if let reason, !reason.isEmpty {
                return "实时连接已断开：\(FuguangLog.redactSecrets(reason))"
            }
            return "实时连接已断开。"
        }
    }
}

// MARK: - QwenRealtimeConfiguration

/// Connection and media parameters for Alibaba Cloud Bailian `qwen3.8-omni-flash-realtime`.
/// API keys are NEVER stored in this struct or embedded in the WebSocket URL (sent exclusively via `Authorization: Bearer`).
public struct QwenRealtimeConfiguration: Codable, Equatable, Hashable, Sendable {
    public static let defaultModel = "qwen3.8-omni-flash-realtime"
    public static let defaultVisionCriticModel = "qwen3.8-max"
    public static let visionCriticFallbackModels: [String] = ["qwen3.8-max", "qwen3-vl-plus", "qwen-vl-max"]
    public static let defaultVoice = "Tina"
    public static let defaultVideoFrameIntervalSeconds: Double = 1.0
    public static let maxImageBase64Bytes = 256_000
    public static let realtimePath = "/api-ws/v1/realtime"
    public static let compatibleChatCompletionsPath = "/compatible-mode/v1/chat/completions"

    public var workspaceID: String
    public var region: QwenRegion
    public var customWebSocketURLString: String
    public var model: String
    public var voice: String
    public var videoFrameIntervalSeconds: Double
    public var visionCriticModel: String

    public init(
        workspaceID: String = "",
        region: QwenRegion = .beijing,
        customWebSocketURLString: String = "",
        model: String = QwenRealtimeConfiguration.defaultModel,
        voice: String = QwenRealtimeConfiguration.defaultVoice,
        videoFrameIntervalSeconds: Double = QwenRealtimeConfiguration.defaultVideoFrameIntervalSeconds,
        visionCriticModel: String = QwenRealtimeConfiguration.defaultVisionCriticModel
    ) {
        self.workspaceID = workspaceID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.region = region
        self.customWebSocketURLString = customWebSocketURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = trimmedModel.isEmpty ? Self.defaultModel : trimmedModel
        let trimmedVoice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        self.voice = trimmedVoice.isEmpty ? Self.defaultVoice : trimmedVoice
        self.videoFrameIntervalSeconds = clampFinite(videoFrameIntervalSeconds, to: 0.5...5.0, fallback: Self.defaultVideoFrameIntervalSeconds)
        let trimmedVisionModel = visionCriticModel.trimmingCharacters(in: .whitespacesAndNewlines)
        self.visionCriticModel = trimmedVisionModel.isEmpty ? Self.defaultVisionCriticModel : trimmedVisionModel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let workspaceID = try container.decodeIfPresent(String.self, forKey: .workspaceID) ?? ""
        let region = try container.decodeIfPresent(QwenRegion.self, forKey: .region) ?? .beijing
        let customWebSocketURLString = try container.decodeIfPresent(String.self, forKey: .customWebSocketURLString) ?? ""
        let model = try container.decodeIfPresent(String.self, forKey: .model) ?? Self.defaultModel
        let voice = try container.decodeIfPresent(String.self, forKey: .voice) ?? Self.defaultVoice
        let videoFrameIntervalSeconds = try container.decodeIfPresent(Double.self, forKey: .videoFrameIntervalSeconds)
            ?? Self.defaultVideoFrameIntervalSeconds
        let visionCriticModel = try container.decodeIfPresent(String.self, forKey: .visionCriticModel)
            ?? Self.defaultVisionCriticModel
        self.init(
            workspaceID: workspaceID,
            region: region,
            customWebSocketURLString: customWebSocketURLString,
            model: model,
            voice: voice,
            videoFrameIntervalSeconds: videoFrameIntervalSeconds,
            visionCriticModel: visionCriticModel
        )
    }

    public var isConfigured: Bool {
        (try? resolveWebSocketURL()) != nil
    }

    /// Resolves and strictly validates the encrypted `wss://` WebSocket endpoint (never embedding any API key).
    public func resolveWebSocketURL() throws -> URL {
        let resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultModel
            : model.trimmingCharacters(in: .whitespacesAndNewlines)

        if region == .custom {
            let trimmed = customWebSocketURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, var components = URLComponents(string: trimmed) else {
                throw QwenRealtimeError.invalidWebSocketURL(trimmed)
            }
            let scheme = (components.scheme ?? "").lowercased()
            guard scheme == "wss" else {
                throw QwenRealtimeError.insecureWebSocketScheme(scheme.isEmpty ? "(空)" : scheme)
            }
            guard let host = components.host, !host.isEmpty else {
                throw QwenRealtimeError.invalidWebSocketURL(trimmed)
            }
            // Strip any accidental secret-bearing query parameters so credentials only travel via Authorization header.
            let forbiddenQueryKeys: Set<String> = ["api_key", "apikey", "key", "token", "access_token", "authorization"]
            var items = (components.queryItems ?? []).filter { !forbiddenQueryKeys.contains($0.name.lowercased()) }
            if !items.contains(where: { $0.name == "model" }) {
                items.append(URLQueryItem(name: "model", value: resolvedModel))
            }
            components.queryItems = items
            guard let url = components.url else {
                throw QwenRealtimeError.invalidWebSocketURL(trimmed)
            }
            return url
        }

        let trimmedWorkspace = workspaceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWorkspace.isEmpty else {
            throw QwenRealtimeError.missingWorkspaceID
        }
        guard Self.isValidWorkspaceID(trimmedWorkspace) else {
            throw QwenRealtimeError.invalidWorkspaceID(trimmedWorkspace)
        }
        guard let hostSuffix = region.hostSuffix else {
            throw QwenRealtimeError.invalidWebSocketURL(trimmedWorkspace)
        }

        var components = URLComponents()
        components.scheme = "wss"
        components.host = "\(trimmedWorkspace).\(hostSuffix)"
        components.path = Self.realtimePath
        components.queryItems = [URLQueryItem(name: "model", value: resolvedModel)]

        guard let url = components.url else {
            throw QwenRealtimeError.invalidWebSocketURL("\(trimmedWorkspace).\(hostSuffix)")
        }
        return url
    }

    /// Resolves the Bailian OpenAI-compatible HTTPS chat completions endpoint
    /// (`https://{workspaceID}.{regionHost}/compatible-mode/v1/chat/completions`),
    /// powering both `QwenVisionCriticClient` and single-key AI Darkroom without exposing credentials in the URL.
    public func resolveCompatibleChatCompletionsURL() throws -> URL {
        if region == .custom {
            let trimmed = customWebSocketURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let parsed = URLComponents(string: trimmed) else {
                throw QwenRealtimeError.invalidWebSocketURL(trimmed)
            }
            let scheme = (parsed.scheme ?? "").lowercased()
            guard scheme == "wss" || scheme == "https" else {
                throw QwenRealtimeError.insecureWebSocketScheme(scheme.isEmpty ? "(空)" : scheme)
            }
            guard let host = parsed.host, !host.isEmpty else {
                throw QwenRealtimeError.invalidWebSocketURL(trimmed)
            }
            var components = URLComponents()
            components.scheme = "https"
            components.host = host
            components.port = parsed.port
            components.path = Self.compatibleChatCompletionsPath
            guard let url = components.url else {
                throw QwenRealtimeError.invalidWebSocketURL(trimmed)
            }
            return url
        }

        let trimmedWorkspace = workspaceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWorkspace.isEmpty else {
            throw QwenRealtimeError.missingWorkspaceID
        }
        guard Self.isValidWorkspaceID(trimmedWorkspace) else {
            throw QwenRealtimeError.invalidWorkspaceID(trimmedWorkspace)
        }
        guard let hostSuffix = region.hostSuffix else {
            throw QwenRealtimeError.invalidWebSocketURL(trimmedWorkspace)
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "\(trimmedWorkspace).\(hostSuffix)"
        components.path = Self.compatibleChatCompletionsPath

        guard let url = components.url else {
            throw QwenRealtimeError.invalidWebSocketURL("\(trimmedWorkspace).\(hostSuffix)")
        }
        return url
    }

    private static func isValidWorkspaceID(_ value: String) -> Bool {
        guard value.count >= 3, value.count <= 64 else { return false }
        guard let first = value.first, let last = value.last,
              first.isASCII && (first.isLetter || first.isNumber),
              last.isASCII && (last.isLetter || last.isNumber) else {
            return false
        }
        return value.allSatisfy { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-")
        }
    }
}
