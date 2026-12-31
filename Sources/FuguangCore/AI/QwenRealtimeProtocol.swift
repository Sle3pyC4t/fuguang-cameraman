import Foundation

// MARK: - Client -> Server Wire Event Encoder

/// Pure-Foundation JSON wire encoder for Alibaba Cloud Bailian `qwen3.8-omni-flash-realtime` WebSocket client events.
public enum QwenRealtimeClientEvent: Sendable {

    /// Generates a compact, unique client `event_id`.
    public static func nextEventID() -> String {
        let compact = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)
        return "evt_\(compact)"
    }

    /// Encodes `session.update` using Bailian's official nested `audio.{input,output}.format` PCM16 schema,
    /// `qwen3-asr-flash-realtime` user-speech transcription, VAD (`server_vad` by default for crisp short-utterance
    /// response) with barge-in (`interrupt_response`), voice, instructions, and flat tool definitions.
    public static func sessionUpdate(
        instructions: String,
        voice: String = QwenRealtimeConfiguration.defaultVoice,
        tools: [AgentToolDefinition] = [],
        modalities: [String] = ["text", "audio"],
        enableSemanticVAD: Bool = false,
        interruptResponse: Bool = true,
        eventID: String = nextEventID()
    ) -> String {
        let resolvedVoice = voice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? QwenRealtimeConfiguration.defaultVoice
            : voice.trimmingCharacters(in: .whitespacesAndNewlines)

        let flatTools: [AgentJSONValue] = tools.map { tool in
            .object([
                "type": .string("function"),
                "name": .string(tool.function.name),
                "description": .string(tool.function.description),
                "parameters": tool.function.parameters
            ])
        }

        let turnDetection: AgentJSONValue = enableSemanticVAD
            ? .object([
                "type": .string("semantic_vad"),
                "threshold": .number(0.5),
                "prefix_padding_ms": .number(300),
                "silence_duration_ms": .number(800),
                "create_response": .bool(true),
                "interrupt_response": .bool(interruptResponse)
            ])
            : .object([
                "type": .string("server_vad"),
                "threshold": .number(0.45),
                "prefix_padding_ms": .number(300),
                "silence_duration_ms": .number(650),
                "create_response": .bool(true),
                "interrupt_response": .bool(interruptResponse)
            ])

        var sessionObject: [String: AgentJSONValue] = [
            "modalities": .array(modalities.map { .string($0) }),
            "instructions": .string(instructions),
            "voice": .string(resolvedVoice),
            "input_audio_transcription": .object([
                "model": .string("qwen3-asr-flash-realtime")
            ]),
            "audio": .object([
                "input": .object([
                    "format": .object([
                        "type": .string("pcm"),
                        "sample_rate": .number(16_000)
                    ])
                ]),
                "output": .object([
                    "format": .object([
                        "type": .string("pcm"),
                        "sample_rate": .number(24_000)
                    ]),
                    "voice": .string(resolvedVoice)
                ])
            ]),
            "turn_detection": turnDetection,
            "tools": .array(flatTools)
        ]
        if !flatTools.isEmpty {
            sessionObject["tool_choice"] = .string("auto")
        }

        let payload: AgentJSONValue = .object([
            "event_id": .string(eventID),
            "type": .string("session.update"),
            "session": .object(sessionObject)
        ])
        return payload.compactJSONString()
    }

    /// Encodes `input_audio_buffer.append` carrying Base64 16kHz mono PCM16 audio samples.
    public static func inputAudioAppend(
        pcm16Data: Data,
        eventID: String = nextEventID()
    ) -> String {
        let payload: AgentJSONValue = .object([
            "event_id": .string(eventID),
            "type": .string("input_audio_buffer.append"),
            "audio": .string(pcm16Data.base64EncodedString())
        ])
        return payload.compactJSONString()
    }

    /// Encodes `input_image_buffer.append` carrying Base64 JPEG video/inspection frames,
    /// strictly enforcing the `<= 256_000` Base64-byte wire ceiling.
    public static func inputImageAppend(
        jpegData: Data,
        maxBase64Bytes: Int = QwenRealtimeConfiguration.maxImageBase64Bytes,
        eventID: String = nextEventID()
    ) throws -> String {
        let base64 = jpegData.base64EncodedString()
        let byteCount = base64.utf8.count
        guard byteCount <= maxBase64Bytes else {
            throw QwenRealtimeError.imagePayloadTooLarge(base64Bytes: byteCount, maxBytes: maxBase64Bytes)
        }
        let payload: AgentJSONValue = .object([
            "event_id": .string(eventID),
            "type": .string("input_image_buffer.append"),
            "image": .string(base64)
        ])
        return payload.compactJSONString()
    }

    /// Encodes `conversation.item.create` injecting a quick user text utterance into the realtime session.
    public static func conversationUserTextCreate(
        text: String,
        eventID: String = nextEventID()
    ) -> String {
        let payload: AgentJSONValue = .object([
            "event_id": .string(eventID),
            "type": .string("conversation.item.create"),
            "item": .object([
                "type": .string("message"),
                "role": .string("user"),
                "content": .array([
                    .object([
                        "type": .string("input_text"),
                        "text": .string(text)
                    ])
                ])
            ])
        ])
        return payload.compactJSONString()
    }

    /// Encodes `conversation.item.create` returning a `function_call_output` payload for `callID`.
    public static func functionCallOutputCreate(
        callID: String,
        outputJSON: String,
        eventID: String = nextEventID()
    ) -> String {
        let payload: AgentJSONValue = .object([
            "event_id": .string(eventID),
            "type": .string("conversation.item.create"),
            "item": .object([
                "type": .string("function_call_output"),
                "call_id": .string(callID),
                "output": .string(outputJSON)
            ])
        ])
        return payload.compactJSONString()
    }

    /// Encodes `response.create` prompting the model to speak or continue acting after tool outputs or text input.
    public static func responseCreate(
        instructions: String? = nil,
        eventID: String = nextEventID()
    ) -> String {
        var root: [String: AgentJSONValue] = [
            "event_id": .string(eventID),
            "type": .string("response.create")
        ]
        if let instructions {
            let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                root["response"] = .object([
                    "instructions": .string(trimmed)
                ])
            }
        }
        return AgentJSONValue.object(root).compactJSONString()
    }

    /// Encodes `response.cancel` to abort an in-progress model response immediately.
    public static func responseCancel(eventID: String = nextEventID()) -> String {
        let payload: AgentJSONValue = .object([
            "event_id": .string(eventID),
            "type": .string("response.cancel")
        ])
        return payload.compactJSONString()
    }
}

// MARK: - Server -> Client Wire Event Decoder

/// Zero-crash decoded server event emitted by `qwen3.8-omni-flash-realtime`.
/// Accepts both OpenAI/Bailian legacy (`response.audio.*`) and GA (`response.output_audio.*`) event names.
public enum QwenRealtimeServerEvent: Equatable, Sendable {
    case sessionCreated(sessionID: String?)
    case sessionUpdated(sessionID: String?)
    case speechStarted(itemID: String?)
    case speechStopped(itemID: String?)
    case inputAudioBufferCommitted(itemID: String?)
    case inputAudioTranscriptionCompleted(itemID: String?, transcript: String)
    case inputAudioTranscriptionFailed(itemID: String?, errorMessage: String?)
    case responseCreated(responseID: String?)
    case responseDone(responseID: String?, status: String?, errorMessage: String?)
    case audioDelta(responseID: String?, itemID: String?, pcm24kData: Data)
    case audioDone(responseID: String?, itemID: String?)
    case transcriptDelta(responseID: String?, itemID: String?, delta: String)
    case transcriptDone(responseID: String?, itemID: String?, text: String)
    case messageItemDone(responseID: String?, itemID: String?, text: String)
    case functionCallItemAdded(callID: String, name: String, itemID: String?)
    case functionCallArgumentsDelta(callID: String, delta: String)
    case functionCallArgumentsDone(callID: String, name: String?, arguments: String)
    case functionCallItemDone(callID: String, name: String, arguments: String, itemID: String?)
    case error(code: String?, message: String)
    case ignored(type: String)
    case malformed(rawPreview: String)

    /// Decodes a UTF-8 WebSocket JSON text frame without ever throwing or crashing.
    public static func decode(from text: String) -> QwenRealtimeServerEvent {
        guard let data = text.data(using: .utf8) else {
            return .malformed(rawPreview: FuguangLog.redactSecrets(String(text.prefix(120))))
        }
        return decode(from: data)
    }

    /// Decodes a raw WebSocket JSON `Data` payload without ever throwing or crashing.
    public static func decode(from data: Data) -> QwenRealtimeServerEvent {
        guard let root = try? JSONDecoder().decode(AgentJSONValue.self, from: data),
              let object = root.objectValue,
              let eventType = object["type"]?.stringValue,
              !eventType.isEmpty else {
            let preview = String(data: data.prefix(120), encoding: .utf8) ?? "<binary \(data.count)B>"
            return .malformed(rawPreview: FuguangLog.redactSecrets(preview))
        }

        let responseID = object["response_id"]?.stringValue ?? object["response"]?["id"]?.stringValue
        let itemID = object["item_id"]?.stringValue ?? object["item"]?["id"]?.stringValue

        switch eventType {
        case "session.created":
            return .sessionCreated(sessionID: object["session"]?["id"]?.stringValue)

        case "session.updated":
            return .sessionUpdated(sessionID: object["session"]?["id"]?.stringValue)

        case "input_audio_buffer.speech_started":
            return .speechStarted(itemID: itemID)

        case "input_audio_buffer.speech_stopped":
            return .speechStopped(itemID: itemID)

        case "input_audio_buffer.committed":
            return .inputAudioBufferCommitted(itemID: itemID)

        case "conversation.item.input_audio_transcription.completed":
            let transcript = object["transcript"]?.stringValue ?? ""
            return .inputAudioTranscriptionCompleted(itemID: itemID, transcript: transcript)

        case "conversation.item.input_audio_transcription.failed":
            let rawErr = object["error"]?["message"]?.stringValue
                ?? object["message"]?.stringValue
            let redacted = rawErr.flatMap { msg -> String? in
                let trimmed = msg.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : FuguangLog.redactSecrets(trimmed)
            }
            return .inputAudioTranscriptionFailed(itemID: itemID, errorMessage: redacted)

        case "response.created":
            return .responseCreated(responseID: responseID)

        case "response.done":
            let status = object["response"]?["status"]?.stringValue
            let rawErr = object["response"]?["status_details"]?["error"]?["message"]?.stringValue
                ?? object["response"]?["status_details"]?["reason"]?.stringValue
            let redacted = rawErr.flatMap { msg -> String? in
                let trimmed = msg.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : FuguangLog.redactSecrets(trimmed)
            }
            return .responseDone(responseID: responseID, status: status, errorMessage: redacted)

        case "response.audio.delta", "response.output_audio.delta":
            let b64 = object["delta"]?.stringValue ?? ""
            guard !b64.isEmpty, let pcm = Data(base64Encoded: b64) else {
                return .ignored(type: eventType)
            }
            return .audioDelta(responseID: responseID, itemID: itemID, pcm24kData: pcm)

        case "response.audio.done", "response.output_audio.done":
            return .audioDone(responseID: responseID, itemID: itemID)

        case "response.audio_transcript.delta",
             "response.output_audio_transcript.delta",
             "response.text.delta",
             "response.output_text.delta":
            let delta = object["delta"]?.stringValue ?? ""
            return .transcriptDelta(responseID: responseID, itemID: itemID, delta: delta)

        case "response.audio_transcript.done",
             "response.output_audio_transcript.done",
             "response.text.done",
             "response.output_text.done":
            let text = object["transcript"]?.stringValue ?? object["text"]?.stringValue ?? ""
            return .transcriptDone(responseID: responseID, itemID: itemID, text: text)

        case "response.output_item.added":
            guard let item = object["item"]?.objectValue,
                  item["type"]?.stringValue == "function_call",
                  let callID = item["call_id"]?.stringValue, !callID.isEmpty,
                  let name = item["name"]?.stringValue, !name.isEmpty else {
                return .ignored(type: eventType)
            }
            return .functionCallItemAdded(callID: callID, name: name, itemID: item["id"]?.stringValue)

        case "response.function_call_arguments.delta":
            guard let callID = object["call_id"]?.stringValue, !callID.isEmpty else {
                return .ignored(type: eventType)
            }
            return .functionCallArgumentsDelta(callID: callID, delta: object["delta"]?.stringValue ?? "")

        case "response.function_call_arguments.done":
            guard let callID = object["call_id"]?.stringValue, !callID.isEmpty else {
                return .ignored(type: eventType)
            }
            let args = serializedArguments(from: object["arguments"])
            return .functionCallArgumentsDone(
                callID: callID,
                name: object["name"]?.stringValue,
                arguments: args
            )

        case "response.output_item.done":
            guard let item = object["item"]?.objectValue else {
                return .ignored(type: eventType)
            }
            let itemType = item["type"]?.stringValue ?? ""
            if itemType == "function_call",
               let callID = item["call_id"]?.stringValue, !callID.isEmpty,
               let name = item["name"]?.stringValue, !name.isEmpty {
                let args = serializedArguments(from: item["arguments"])
                return .functionCallItemDone(
                    callID: callID,
                    name: name,
                    arguments: args,
                    itemID: item["id"]?.stringValue
                )
            }
            if itemType == "message" {
                let extracted = extractMessageContentText(from: item["content"])
                if !extracted.isEmpty {
                    return .messageItemDone(responseID: responseID, itemID: item["id"]?.stringValue, text: extracted)
                }
            }
            return .ignored(type: eventType)

        case "error":
            let errObj = object["error"]?.objectValue
            let code = errObj?["code"]?.stringValue ?? object["code"]?.stringValue
            let rawMessage = errObj?["message"]?.stringValue
                ?? object["message"]?.stringValue
                ?? "Unknown realtime error"
            return .error(code: code, message: FuguangLog.redactSecrets(rawMessage))

        default:
            return .ignored(type: eventType)
        }
    }

    private static func extractMessageContentText(from value: AgentJSONValue?) -> String {
        guard let parts = value?.arrayValue else { return "" }
        let pieces: [String] = parts.compactMap { part in
            let raw = part["transcript"]?.stringValue ?? part["text"]?.stringValue
            let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        return pieces.joined(separator: " ")
    }

    private static func serializedArguments(from value: AgentJSONValue?) -> String {
        guard let value else { return "{}" }
        switch value {
        case .string(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "{}" : trimmed
        case .object:
            return value.compactJSONString()
        default:
            return "{}"
        }
    }
}
