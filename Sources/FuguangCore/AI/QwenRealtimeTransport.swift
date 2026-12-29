import Foundation

// MARK: - Injectable WebSocket Transport Protocol

/// Minimal async WebSocket transport abstraction enabling deterministic offline unit tests
/// alongside Apple `URLSessionWebSocketTask` in production.
public protocol QwenRealtimeTransport: Sendable {
    func connect(url: URL, headers: [String: String]) async throws
    func send(text: String) async throws
    func receive() async throws -> String
    func close(code: URLSessionWebSocketTask.CloseCode, reason: String?) async
}

/// Production `URLSessionWebSocketTask` transport with `Authorization: Bearer` header injection.
public actor URLSessionQwenRealtimeTransport: QwenRealtimeTransport {
    private let session: URLSession
    private var webSocketTask: URLSessionWebSocketTask?

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func connect(url: URL, headers: [String: String]) async throws {
        await close(code: .normalClosure, reason: nil)
        var request = URLRequest(url: url)
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let task = session.webSocketTask(with: request)
        self.webSocketTask = task
        task.resume()
    }

    public func send(text: String) async throws {
        guard let task = webSocketTask else {
            throw QwenRealtimeError.transportClosed(reason: "连接尚未建立")
        }
        try await task.send(.string(text))
    }

    public func receive() async throws -> String {
        guard let task = webSocketTask else {
            throw QwenRealtimeError.transportClosed(reason: "连接尚未建立")
        }
        let message = try await task.receive()
        switch message {
        case .string(let text):
            return text
        case .data(let data):
            return String(data: data, encoding: .utf8) ?? ""
        @unknown default:
            return ""
        }
    }

    public func close(code: URLSessionWebSocketTask.CloseCode = .normalClosure, reason: String? = nil) async {
        let task = webSocketTask
        webSocketTask = nil
        task?.cancel(with: code, reason: reason?.data(using: .utf8))
    }
}

// MARK: - Realtime Session Callbacks

/// Media and barge-in callbacks invoked by `QwenRealtimeSessionController` for the local audio engine.
public struct QwenRealtimeCallbacks: Sendable {
    /// Invoked whenever the server streams a decoded 24kHz mono PCM16 audio chunk for playback.
    public var onAudioDelta: (@Sendable (Data) async -> Void)?
    /// Invoked immediately (<20ms) on `input_audio_buffer.speech_started` or user cancel to flush speaker audio.
    public var onBargeInFlushAudio: (@Sendable () async -> Void)?
    /// Invoked when the underlying WebSocket transport connects or disconnects.
    public var onConnectionStateChanged: (@Sendable (Bool) async -> Void)?

    public init(
        onAudioDelta: (@Sendable (Data) async -> Void)? = nil,
        onBargeInFlushAudio: (@Sendable () async -> Void)? = nil,
        onConnectionStateChanged: (@Sendable (Bool) async -> Void)? = nil
    ) {
        self.onAudioDelta = onAudioDelta
        self.onBargeInFlushAudio = onBargeInFlushAudio
        self.onConnectionStateChanged = onConnectionStateChanged
    }
}
