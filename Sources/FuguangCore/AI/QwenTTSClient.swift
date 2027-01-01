import Foundation

// MARK: - Errors & Transport Protocol

/// Typed errors emitted by `QwenTTSClient` (`qwen3-tts-flash` SSE 24kHz PCM synthesis).
public enum QwenTTSError: Error, LocalizedError, Equatable, Sendable {
    case missingAPIKey
    case emptyText
    case invalidEndpoint(String)
    case httpError(statusCode: Int, message: String)
    case audioDownloadFailed(String)
    case emptyAudioResponse
    case timeout
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey: return "请先在设置中填写阿里云百炼 API Key。"
        case .emptyText: return "语音合成文本为空。"
        case .invalidEndpoint(let raw):
            return "语音服务地址无效：\(FuguangLog.redactSecrets(String(raw.prefix(64))))"
        case .httpError(let statusCode, let message):
            return "通义语音服务报错（HTTP \(statusCode)）：\(FuguangLog.redactSecrets(message))"
        case .audioDownloadFailed(let reason):
            return "语音音频下载失败：\(FuguangLog.redactSecrets(reason))"
        case .emptyAudioResponse: return "通义语音服务未返回有效音频数据。"
        case .timeout: return "通义语音服务响应超时。"
        case .cancelled: return "语音播放已打断。"
        }
    }
}

/// Wire event emitted by `QwenTTSTransport` so `URLSession.AsyncBytes` never crosses actor boundaries.
public enum QwenTTSWireChunk: Sendable, Equatable {
    case response(statusCode: Int, contentType: String)
    case line(String)
}

/// Injectable streaming transport for `QwenTTSClient` (`URLSession.bytes(for:)` in production, mocks in tests).
public protocol QwenTTSTransport: Sendable {
    func openStream(for request: URLRequest) -> AsyncThrowingStream<QwenTTSWireChunk, Error>
    func fetchAudio(from url: URL, timeoutSeconds: Double) async throws -> (Data, Int)
}

/// Production `URLSession` SSE streaming transport for `qwen3-tts-flash`.
public struct URLSessionQwenTTSTransport: QwenTTSTransport, Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func openStream(for request: URLRequest) -> AsyncThrowingStream<QwenTTSWireChunk, Error> {
        let activeSession = session
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await activeSession.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        continuation.finish(throwing: QwenTTSError.httpError(statusCode: 0, message: "非 HTTP 响应"))
                        return
                    }
                    let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
                    continuation.yield(.response(statusCode: http.statusCode, contentType: contentType))
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        continuation.yield(.line(line))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: QwenTTSError.cancelled)
                } catch let urlError as URLError {
                    switch urlError.code {
                    case .cancelled: continuation.finish(throwing: QwenTTSError.cancelled)
                    case .timedOut: continuation.finish(throwing: QwenTTSError.timeout)
                    default: continuation.finish(throwing: urlError)
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func fetchAudio(from url: URL, timeoutSeconds: Double) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = max(1.0, timeoutSeconds)
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

private final class QwenTTSMinimalPayloadCache: @unchecked Sendable {
    private let lock = NSLock()
    private var hosts: Set<String> = []

    func prefersMinimal(host: String) -> Bool {
        guard !host.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        return hosts.contains(host)
    }

    func markPrefersMinimal(host: String) {
        guard !host.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        hosts.insert(host)
    }
}

// MARK: - QwenTTSClient

/// Pure-Foundation streaming TTS client for Alibaba Cloud Bailian `qwen3-tts-flash` SSE 24kHz mono PCM16.
public actor QwenTTSClient {
    public static let sampleRate: Int = 24_000
    public static let defaultTimeoutSeconds: Double = 15.0

    private let transport: any QwenTTSTransport
    private let minimalPayloadCache = QwenTTSMinimalPayloadCache()

    public init(transport: any QwenTTSTransport = URLSessionQwenTTSTransport()) {
        self.transport = transport
    }

    /// Builds a Bailian `qwen3-tts-flash` SSE POST request (credentials strictly in `Authorization: Bearer`).
    /// Per official DashScope `qwen3-tts-flash` schema, `"language_type"` resides inside `"input"`.
    public static func buildRequest(
        text: String,
        configuration: QwenRealtimeConfiguration,
        apiKey: String,
        timeoutSeconds: Double = QwenTTSClient.defaultTimeoutSeconds,
        includeAudioParameters: Bool = true
    ) throws -> URLRequest {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw QwenTTSError.missingAPIKey }
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { throw QwenTTSError.emptyText }

        let endpoint: URL
        do {
            endpoint = try configuration.resolveTTSGenerationURL()
        } catch {
            throw QwenTTSError.invalidEndpoint(error.localizedDescription)
        }

        let voice = QwenRealtimeConfiguration.normalizedTTSVoice(configuration.voice)
        var bodyDict: [String: AgentJSONValue] = [
            "model": .string(QwenRealtimeConfiguration.defaultTTSModel),
            "input": .object([
                "text": .string(trimmedText),
                "voice": .string(voice),
                "language_type": .string("Chinese")
            ])
        ]
        if includeAudioParameters {
            bodyDict["parameters"] = .object([
                "format": .string("pcm"),
                "sample_rate": .number(Double(sampleRate))
            ])
        }
        let body: AgentJSONValue = .object(bodyDict)

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = max(1.0, timeoutSeconds)
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("enable", forHTTPHeaderField: "X-DashScope-SSE")
        request.httpBody = body.compactJSONString().data(using: .utf8)
        return request
    }

    /// Strips a leading `RIFF....WAVE` header (walking to `"data"` subchunk or canonical 44 bytes)
    /// so raw 24kHz mono Int16 PCM streams play cleanly without a startup click.
    public static func stripWAVHeaderIfPresent(_ data: Data) -> Data {
        guard data.count >= 12 else { return data }
        let bytes = [UInt8](data.prefix(min(data.count, 512)))
        guard bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
              bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45 else {
            return data
        }

        var offset = 12
        while offset + 8 <= bytes.count {
            let isData = bytes[offset] == 0x64 && bytes[offset + 1] == 0x61
                && bytes[offset + 2] == 0x74 && bytes[offset + 3] == 0x61
            let chunkSize = Int(UInt32(bytes[offset + 4]) | (UInt32(bytes[offset + 5]) << 8)
                | (UInt32(bytes[offset + 6]) << 16) | (UInt32(bytes[offset + 7]) << 24))
            if isData {
                let pcmStart = offset + 8
                return pcmStart <= data.count ? Data(data.dropFirst(pcmStart)) : Data()
            }
            let padded = chunkSize + (chunkSize & 1)
            if padded < 0 || offset + 8 + padded <= offset { break }
            offset += 8 + padded
        }
        return data.count >= 44 ? Data(data.dropFirst(44)) : Data()
    }

    /// Streams 24kHz mono Int16 PCM chunks via `qwen3-tts-flash` SSE, stripping any leading WAV header
    /// on the first chunk, retrying once with minimal official payload on HTTP 400, and falling back to
    /// `output.audio.url` when non-SSE JSON is returned.
    nonisolated public func streamSpeechPCM24k(
        text: String,
        configuration: QwenRealtimeConfiguration,
        apiKey: String,
        timeoutSeconds: Double = QwenTTSClient.defaultTimeoutSeconds
    ) -> AsyncThrowingStream<Data, Error> {
        let activeTransport = transport
        let payloadCache = minimalPayloadCache
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let hostKey = (try? configuration.resolveTTSGenerationURL().host?.lowercased()) ?? ""
                    let includeParams = !payloadCache.prefersMinimal(host: hostKey)
                    let primaryRequest = try Self.buildRequest(
                        text: text,
                        configuration: configuration,
                        apiKey: apiKey,
                        timeoutSeconds: timeoutSeconds,
                        includeAudioParameters: includeParams
                    )
                    do {
                        try await Self.pumpSpeechStream(
                            request: primaryRequest,
                            transport: activeTransport,
                            timeoutSeconds: timeoutSeconds,
                            continuation: continuation
                        )
                    } catch QwenTTSError.httpError(statusCode: 400, let message) where includeParams {
                        FuguangLog.warning(
                            "QwenTTS HTTP 400 with parameters (\(message)); retrying minimal official payload",
                            category: .network
                        )
                        let fallbackRequest = try Self.buildRequest(
                            text: text,
                            configuration: configuration,
                            apiKey: apiKey,
                            timeoutSeconds: timeoutSeconds,
                            includeAudioParameters: false
                        )
                        try await Self.pumpSpeechStream(
                            request: fallbackRequest,
                            transport: activeTransport,
                            timeoutSeconds: timeoutSeconds,
                            continuation: continuation
                        )
                        payloadCache.markPrefersMinimal(host: hostKey)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: QwenTTSError.cancelled)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Synthesizes `"你好"` end-to-end against `qwen3-tts-flash` and returns exact first-audio latency in ms.
    public func probeTTS(
        configuration: QwenRealtimeConfiguration,
        apiKey: String,
        timeoutSeconds: Double = 8.0
    ) async throws -> Int {
        let boundedTimeout = max(1.0, timeoutSeconds)
        let startedAt = Date()
        let stream = streamSpeechPCM24k(
            text: "你好",
            configuration: configuration,
            apiKey: apiKey,
            timeoutSeconds: boundedTimeout
        )

        return try await withThrowingTaskGroup(of: Int.self) { group in
            group.addTask {
                for try await chunk in stream where !chunk.isEmpty {
                    return max(1, Int((Date().timeIntervalSince(startedAt) * 1000.0).rounded()))
                }
                throw QwenTTSError.emptyAudioResponse
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(boundedTimeout * 1_000_000_000))
                throw QwenTTSError.timeout
            }
            guard let elapsedMs = try await group.next() else {
                throw QwenTTSError.emptyAudioResponse
            }
            group.cancelAll()
            return elapsedMs
        }
    }

    // MARK: - Stream Pump & Payload Parsing

    private static func pumpSpeechStream(
        request: URLRequest,
        transport: any QwenTTSTransport,
        timeoutSeconds: Double,
        continuation: AsyncThrowingStream<Data, Error>.Continuation
    ) async throws {
        var httpStatusCode = 200
        var errorLines: [String] = []
        var didStripInitialHeader = false
        var yieldedPCMBytes = 0
        var fallbackAudioURL: URL?

        streamLoop: for try await wire in transport.openStream(for: request) {
            try Task.checkCancellation()
            switch wire {
            case .response(let statusCode, _):
                httpStatusCode = statusCode
            case .line(let rawLine):
                if httpStatusCode < 200 || httpStatusCode >= 300 {
                    if errorLines.count < 24 { errorLines.append(rawLine) }
                    continue
                }
                guard let jsonText = extractJSONPayload(fromSSELine: rawLine),
                      let root = AgentJSONValue.parse(jsonText) else { continue }

                let audioObj = root["output"]?["audio"]
                if audioObj == nil, let code = root["code"]?.stringValue, !code.isEmpty {
                    let msg = root["message"]?.stringValue ?? code
                    throw QwenTTSError.httpError(statusCode: httpStatusCode, message: "\(code): \(msg)")
                }
                if let rawURL = audioObj?["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let parsedURL = URL(string: rawURL),
                   let scheme = parsedURL.scheme?.lowercased(), scheme == "https" || scheme == "http" {
                    fallbackAudioURL = parsedURL
                }
                if let base64 = audioObj?["data"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !base64.isEmpty, let decoded = Data(base64Encoded: base64), !decoded.isEmpty {
                    let pcmChunk = didStripInitialHeader ? decoded : stripWAVHeaderIfPresent(decoded)
                    didStripInitialHeader = true
                    if !pcmChunk.isEmpty {
                        yieldedPCMBytes += pcmChunk.count
                        continuation.yield(pcmChunk)
                    }
                }
                if yieldedPCMBytes > 0,
                   root["output"]?["finish_reason"]?.stringValue?.lowercased() == "stop" {
                    break streamLoop
                }
            }
        }

        if httpStatusCode < 200 || httpStatusCode >= 300 {
            throw QwenTTSError.httpError(statusCode: httpStatusCode, message: extractServerErrorMessage(from: errorLines))
        }

        if yieldedPCMBytes == 0, let audioURL = fallbackAudioURL {
            try Task.checkCancellation()
            let (downloaded, status) = try await transport.fetchAudio(from: audioURL, timeoutSeconds: timeoutSeconds)
            guard (200..<300).contains(status) else {
                throw QwenTTSError.audioDownloadFailed("HTTP \(status)")
            }
            let pcm = stripWAVHeaderIfPresent(downloaded)
            guard !pcm.isEmpty else { throw QwenTTSError.emptyAudioResponse }
            yieldedPCMBytes += pcm.count
            continuation.yield(pcm)
        }

        guard yieldedPCMBytes > 0 else { throw QwenTTSError.emptyAudioResponse }
    }

    private static func extractJSONPayload(fromSSELine rawLine: String) -> String? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(":") else { return nil }
        if trimmed.hasPrefix("data:") {
            let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
            return (!payload.isEmpty && payload != "[DONE]") ? payload : nil
        }
        return trimmed.hasPrefix("{") ? trimmed : nil
    }

    private static func extractServerErrorMessage(from lines: [String]) -> String {
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if let root = AgentJSONValue.parse(joined) {
            let code = root["code"]?.stringValue ?? root["error"]?["code"]?.stringValue
            let msg = root["message"]?.stringValue ?? root["error"]?["message"]?.stringValue
            if let code, let msg, !msg.isEmpty { return FuguangLog.redactSecrets("\(code): \(msg)") }
            if let msg, !msg.isEmpty { return FuguangLog.redactSecrets(msg) }
        }
        let preview = String(joined.prefix(180))
        return preview.isEmpty ? "服务返回错误" : FuguangLog.redactSecrets(preview)
    }
}
