import Foundation

// MARK: - Recursive Sendable JSON Value

/// Recursive, `Sendable`, `Codable` JSON value used for clean tool JSON Schemas and
/// resilient decoding of model-emitted tool-call arguments.
public indirect enum AgentJSONValue: Codable, Sendable, Equatable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([AgentJSONValue])
    case object([String: AgentJSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolValue = try? container.decode(Bool.self) {
            self = .bool(boolValue)
        } else if let numberValue = try? container.decode(Double.self) {
            self = .number(numberValue)
        } else if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
        } else if let arrayValue = try? container.decode([AgentJSONValue].self) {
            self = .array(arrayValue)
        } else if let objectValue = try? container.decode([String: AgentJSONValue].self) {
            self = .object(objectValue)
        } else {
            throw DecodingError.typeMismatch(
                AgentJSONValue.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unsupported JSON value.")
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            if value.isFinite, value.rounded() == value, abs(value) < 9.0e15 {
                try container.encode(Int64(value))
            } else if value.isFinite {
                try container.encode(value)
            } else {
                try container.encodeNil()
            }
        case .string(let value):
            try container.encode(value)
        case .array(let values):
            try container.encode(values)
        case .object(let object):
            try container.encode(object)
        }
    }

    // MARK: Accessors

    public subscript(key: String) -> AgentJSONValue? {
        if case .object(let object) = self {
            return object[key]
        }
        return nil
    }

    public var objectValue: [String: AgentJSONValue]? {
        if case .object(let object) = self { return object }
        return nil
    }

    public var arrayValue: [AgentJSONValue]? {
        if case .array(let values) = self { return values }
        return nil
    }

    /// String value (numbers and booleans are stringified leniently; `null` returns `nil`).
    public var stringValue: String? {
        switch self {
        case .string(let value): return value
        case .number(let value):
            if value.rounded() == value, abs(value) < 9.0e15 { return String(Int64(value)) }
            return String(value)
        case .bool(let value): return value ? "true" : "false"
        default: return nil
        }
    }

    /// Numeric value (numeric strings like `"12.5"` are parsed leniently).
    public var doubleValue: Double? {
        switch self {
        case .number(let value): return value.isFinite ? value : nil
        case .string(let value):
            guard let parsed = Double(value.trimmingCharacters(in: .whitespacesAndNewlines)), parsed.isFinite else {
                return nil
            }
            return parsed
        case .bool(let value): return value ? 1.0 : 0.0
        default: return nil
        }
    }

    public var intValue: Int? {
        guard let value = doubleValue, abs(value) < Double(Int.max) else { return nil }
        return Int(value.rounded())
    }

    /// Boolean value (`"true"`/`"yes"`/`"1"` strings and non-zero numbers parsed leniently).
    public var boolValue: Bool? {
        switch self {
        case .bool(let value): return value
        case .number(let value): return value != 0
        case .string(let value):
            switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "1", "y", "on": return true
            case "false", "no", "0", "n", "off": return false
            default: return nil
            }
        default: return nil
        }
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    // MARK: Serialization

    /// Compact deterministic JSON string (sorted keys) — stable for KV-cache-friendly prompts
    /// and duplicate-tool loop detection.
    public func compactJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return text
    }

    /// Parses a raw JSON string (tolerating markdown fences / prose wrappers) into a JSON value.
    public static func parse(_ rawJSON: String) -> AgentJSONValue? {
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let data = trimmed.data(using: .utf8),
           let value = try? JSONDecoder().decode(AgentJSONValue.self, from: data) {
            return value
        }
        if let data = try? JSONSanitizer.extractJSONObjectData(from: trimmed),
           let value = try? JSONDecoder().decode(AgentJSONValue.self, from: data) {
            return value
        }
        return nil
    }
}

extension AgentJSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: AgentJSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, AgentJSONValue)...) {
        var object: [String: AgentJSONValue] = [:]
        for (key, value) in elements { object[key] = value }
        self = .object(object)
    }
    public init(nilLiteral: ()) { self = .null }
}

// MARK: - Tool Definitions

/// OpenAI-compatible function schema (`{"name", "description", "parameters"}`).
public struct AgentToolFunctionSchema: Codable, Sendable, Equatable, Hashable {
    public let name: String
    public let description: String
    public let parameters: AgentJSONValue

    public init(name: String, description: String, parameters: AgentJSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

/// OpenAI-compatible tool definition (`{"type": "function", "function": {...}}`).
public struct AgentToolDefinition: Codable, Sendable, Equatable, Hashable {
    public let type: String
    public let function: AgentToolFunctionSchema

    public init(function: AgentToolFunctionSchema) {
        self.type = "function"
        self.function = function
    }

    public init(name: String, description: String, parameters: AgentJSONValue) {
        self.init(function: AgentToolFunctionSchema(name: name, description: description, parameters: parameters))
    }

    public var name: String { function.name }
}

// MARK: - Tool Calls

/// A model-emitted tool call (`{"id", "type": "function", "function": {"name", "arguments"}}`).
public struct AgentWireToolCall: Codable, Sendable, Equatable, Hashable {
    public struct FunctionCall: Codable, Sendable, Equatable, Hashable {
        public let name: String
        /// Raw JSON-encoded argument string exactly as emitted by the model.
        public let arguments: String

        public init(name: String, arguments: String) {
            self.name = name
            self.arguments = arguments
        }

        private enum CodingKeys: String, CodingKey {
            case name, arguments
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
            if let raw = try? c.decodeIfPresent(String.self, forKey: .arguments) {
                self.arguments = raw
            } else if let object = try? c.decodeIfPresent(AgentJSONValue.self, forKey: .arguments) {
                self.arguments = object.compactJSONString()
            } else {
                self.arguments = "{}"
            }
        }
    }

    public let id: String
    public let type: String
    public let function: FunctionCall

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.type = "function"
        self.function = FunctionCall(name: name, arguments: arguments)
    }

    public init(id: String, name: String, arguments: AgentJSONValue) {
        self.init(id: id, name: name, arguments: arguments.compactJSONString())
    }

    private enum CodingKeys: String, CodingKey {
        case id, type, function
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = (try? c.decodeIfPresent(String.self, forKey: .id))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.id = rawID.isEmpty ? "call_\(UUID().uuidString.prefix(12).lowercased())" : rawID
        self.type = (try? c.decodeIfPresent(String.self, forKey: .type)) ?? "function"
        self.function = (try? c.decode(FunctionCall.self, forKey: .function)) ?? FunctionCall(name: "", arguments: "{}")
    }

    public var name: String { function.name }

    /// Parsed arguments object (empty object when malformed/blank — never throws).
    public var parsedArguments: AgentJSONValue {
        if let parsed = AgentJSONValue.parse(function.arguments), parsed.objectValue != nil {
            return parsed
        }
        return .object([:])
    }

    /// Canonical signature (`name + sorted-key args`) for duplicate-loop detection.
    public var canonicalSignature: String {
        "\(function.name)|\(parsedArguments.compactJSONString())"
    }
}

// MARK: - Conversation Messages

public enum AgentWireRole: String, Codable, Sendable, Equatable, Hashable {
    case system
    case user
    case assistant
    case tool
}

/// A single message in the continuous multi-turn Vision + Tool-Calling conversation.
///
/// Serialization rules (DeepSeek V4.1 Flash / OpenAI-compatible):
/// - `tool_calls` emitted only for assistant turns with at least one call.
/// - `tool_call_id` emitted only for `role: "tool"` results.
/// - `reasoning_content` is serialized back on assistant turns whenever non-nil (REQUIRED by
///   DeepSeek when replaying thinking-mode tool-call sub-turns).
/// - `role: "tool"` content is ALWAYS plain text (images go in a follow-up `role: "user"` message).
public struct AgentWireMessage: Codable, Sendable, Equatable {
    public var role: AgentWireRole
    public var content: DeepSeekMessageContent?
    public var toolCalls: [AgentWireToolCall]?
    public var toolCallID: String?
    public var reasoningContent: String?

    public init(
        role: AgentWireRole,
        content: DeepSeekMessageContent?,
        toolCalls: [AgentWireToolCall]? = nil,
        toolCallID: String? = nil,
        reasoningContent: String? = nil
    ) {
        self.role = role
        self.content = content
        self.toolCalls = (toolCalls?.isEmpty == false) ? toolCalls : nil
        self.toolCallID = toolCallID
        self.reasoningContent = reasoningContent
    }

    public static func system(_ text: String) -> AgentWireMessage {
        AgentWireMessage(role: .system, content: .text(text))
    }

    public static func user(_ text: String) -> AgentWireMessage {
        AgentWireMessage(role: .user, content: .text(text))
    }

    public static func user(parts: [DeepSeekContentPart]) -> AgentWireMessage {
        AgentWireMessage(role: .user, content: .parts(parts))
    }

    public static func assistant(
        text: String?,
        toolCalls: [AgentWireToolCall] = [],
        reasoningContent: String? = nil
    ) -> AgentWireMessage {
        AgentWireMessage(
            role: .assistant,
            content: text.map { .text($0) },
            toolCalls: toolCalls,
            reasoningContent: reasoningContent
        )
    }

    public static func tool(callID: String, content: String) -> AgentWireMessage {
        AgentWireMessage(role: .tool, content: .text(content), toolCallID: callID)
    }

    private enum CodingKeys: String, CodingKey {
        case role
        case content
        case toolCalls = "tool_calls"
        case toolCallID = "tool_call_id"
        case reasoningContent = "reasoning_content"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.role = (try? c.decode(AgentWireRole.self, forKey: .role)) ?? .assistant
        self.content = try? c.decodeIfPresent(DeepSeekMessageContent.self, forKey: .content)
        let calls = try? c.decodeIfPresent([AgentWireToolCall].self, forKey: .toolCalls)
        self.toolCalls = (calls?.isEmpty == false) ? calls : nil
        self.toolCallID = try? c.decodeIfPresent(String.self, forKey: .toolCallID)
        self.reasoningContent = try? c.decodeIfPresent(String.self, forKey: .reasoningContent)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(role, forKey: .role)
        if let content {
            try c.encode(content, forKey: .content)
        } else {
            // Assistant tool-call turns without text: send an empty string (universally accepted).
            try c.encode("", forKey: .content)
        }
        if role == .assistant, let toolCalls, !toolCalls.isEmpty {
            try c.encode(toolCalls, forKey: .toolCalls)
        }
        if role == .tool, let toolCallID {
            try c.encode(toolCallID, forKey: .toolCallID)
        }
        if role == .assistant, let reasoningContent {
            try c.encode(reasoningContent, forKey: .reasoningContent)
        }
    }

    /// Concatenated plain text of this message (ignores images).
    public var textContent: String {
        switch content {
        case .text(let text):
            return text
        case .parts(let parts):
            return parts.compactMap { part -> String? in
                if case .text(let text) = part { return text }
                return nil
            }.joined(separator: "\n")
        case .none:
            return ""
        }
    }

    /// Number of `image_url` parts carried by this message.
    public var imagePartCount: Int {
        guard case .parts(let parts) = content else { return 0 }
        return parts.reduce(0) { count, part in
            if case .imageURL = part { return count + 1 }
            return count
        }
    }

    /// DeepSeek request-layer sanitization:
    /// - When `stripAllReasoning == true` (i.e. `thinking: .disabled`), strips `reasoning_content`
    ///   from ALL assistant messages so we never send `reasoning_content` on a non-thinking step.
    /// - Otherwise (`thinking: .enabled`), retains `reasoning_content` ONLY on assistant turns
    ///   strictly AFTER the latest `role: "user"` message, stripping stale historical reasoning.
    public static func sanitizedForWireRequest(
        _ messages: [AgentWireMessage],
        stripAllReasoning: Bool = false
    ) -> [AgentWireMessage] {
        if stripAllReasoning {
            return messages.map { message in
                guard message.role == .assistant, message.reasoningContent != nil else { return message }
                var stripped = message
                stripped.reasoningContent = nil
                return stripped
            }
        }
        guard let lastUserIndex = messages.lastIndex(where: { $0.role == .user }) else {
            return messages
        }
        return messages.enumerated().map { index, message in
            guard index < lastUserIndex, message.role == .assistant, message.reasoningContent != nil else {
                return message
            }
            var stripped = message
            stripped.reasoningContent = nil
            return stripped
        }
    }
}

// MARK: - Model Turn

/// One decoded assistant step from the Vision + Tool-Calling loop.
public struct AgentModelTurn: Sendable, Equatable {
    public var assistantText: String?
    public var reasoningContent: String?
    public var toolCalls: [AgentWireToolCall]
    public var finishReason: String?
    public var usage: DeepSeekChatResponse.Usage?

    public init(
        assistantText: String? = nil,
        reasoningContent: String? = nil,
        toolCalls: [AgentWireToolCall] = [],
        finishReason: String? = nil,
        usage: DeepSeekChatResponse.Usage? = nil
    ) {
        let trimmedText = assistantText?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.assistantText = (trimmedText?.isEmpty == false) ? assistantText : nil
        let trimmedReasoning = reasoningContent?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.reasoningContent = (trimmedReasoning?.isEmpty == false) ? reasoningContent : nil
        self.toolCalls = toolCalls
        self.finishReason = finishReason
        self.usage = usage
    }

    /// The assistant message to append back into the continuous conversation (preserving
    /// `reasoning_content` exactly as DeepSeek requires on tool-call sub-turns).
    public func asAssistantMessage() -> AgentWireMessage {
        .assistant(text: assistantText, toolCalls: toolCalls, reasoningContent: reasoningContent)
    }
}

// MARK: - Chat Completions (Tool-Calling) Request / Response

public struct AgentChatRequest: Codable, Sendable, Equatable {
    public let model: String
    public let messages: [AgentWireMessage]
    public let tools: [AgentToolDefinition]?
    public let toolChoice: String?
    public let thinking: DeepSeekThinkingConfig?
    public let enableThinking: Bool?
    public let temperature: Double?
    public let maxTokens: Int
    public let stream: Bool

    public init(
        model: String = DeepSeekConfiguration.defaultModel,
        messages: [AgentWireMessage],
        tools: [AgentToolDefinition],
        thinking: DeepSeekThinkingConfig? = nil,
        temperature: Double? = nil,
        maxTokens: Int,
        enableThinking: Bool? = nil
    ) {
        self.model = model
        self.messages = messages
        self.tools = tools.isEmpty ? nil : tools
        self.toolChoice = tools.isEmpty ? nil : "auto"
        self.thinking = thinking
        self.enableThinking = enableThinking
        // Per DeepSeek V4.1 Flash spec, omit temperature when thinking is enabled.
        self.temperature = thinking?.type == .enabled ? nil : temperature
        self.maxTokens = maxTokens
        self.stream = false
    }

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case tools
        case toolChoice = "tool_choice"
        case thinking
        case enableThinking = "enable_thinking"
        case temperature
        case maxTokens = "max_tokens"
        case stream
    }
}

public struct AgentChatResponse: Codable, Sendable, Equatable {
    public struct ResponseMessage: Codable, Sendable, Equatable {
        public let role: String?
        public let content: String?
        public let reasoningContent: String?
        public let toolCalls: [AgentWireToolCall]?

        public init(
            role: String? = "assistant",
            content: String?,
            reasoningContent: String? = nil,
            toolCalls: [AgentWireToolCall]? = nil
        ) {
            self.role = role
            self.content = content
            self.reasoningContent = reasoningContent
            self.toolCalls = toolCalls
        }

        enum CodingKeys: String, CodingKey {
            case role
            case content
            case reasoningContent = "reasoning_content"
            case toolCalls = "tool_calls"
        }
    }

    public struct Choice: Codable, Sendable, Equatable {
        public let index: Int?
        public let message: ResponseMessage
        public let finishReason: String?

        public init(index: Int? = 0, message: ResponseMessage, finishReason: String? = nil) {
            self.index = index
            self.message = message
            self.finishReason = finishReason
        }

        enum CodingKeys: String, CodingKey {
            case index
            case message
            case finishReason = "finish_reason"
        }
    }

    public let id: String?
    public let model: String?
    public let choices: [Choice]
    public let usage: DeepSeekChatResponse.Usage?

    public init(
        id: String? = nil,
        model: String? = nil,
        choices: [Choice],
        usage: DeepSeekChatResponse.Usage? = nil
    ) {
        self.id = id
        self.model = model
        self.choices = choices
        self.usage = usage
    }
}
