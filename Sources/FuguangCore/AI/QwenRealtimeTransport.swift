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

/// Production `URLSessionWebSocketTask` transport with `Authorization: Bearer` header injection
/// and a 20-second periodic WebSocket `sendPing` keepalive to prevent idle NAT/carrier drops.
public actor URLSessionQwenRealtimeTransport: QwenRealtimeTransport {
    private let session: URLSession
    private let pingIntervalSeconds: Double
    private var webSocketTask: URLSessionWebSocketTask?
    private var pingTask: Task<Void, Never>?

    public init(session: URLSession = .shared, pingIntervalSeconds: Double = 20.0) {
        self.session = session
        self.pingIntervalSeconds = max(5.0, pingIntervalSeconds)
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
        startKeepalivePingLoop(for: task)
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
        let existingPing = pingTask
        pingTask = nil
        existingPing?.cancel()

        let task = webSocketTask
        webSocketTask = nil
        task?.cancel(with: code, reason: reason?.data(using: .utf8))
    }

    private func startKeepalivePingLoop(for task: URLSessionWebSocketTask) {
        pingTask?.cancel()
        let intervalNanos = UInt64(pingIntervalSeconds * 1_000_000_000)
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNanos)
                guard !Task.isCancelled else { return }
                let stillActive = await self?.isActiveTask(task) ?? false
                guard stillActive else { return }
                let pingError: Error? = await withCheckedContinuation { cont in
                    task.sendPing { error in
                        cont.resume(returning: error)
                    }
                }
                if let pingError {
                    FuguangLog.warning("Qwen-Omni WebSocket ping failed; cancelling dead socket", error: pingError, category: .network)
                    await self?.cancelDeadPingTask(task)
                    return
                }
            }
        }
    }

    private func cancelDeadPingTask(_ task: URLSessionWebSocketTask) {
        guard webSocketTask === task else { return }
        task.cancel(with: .abnormalClosure, reason: "ping_failed".data(using: .utf8))
    }

    private func isActiveTask(_ task: URLSessionWebSocketTask) -> Bool {
        webSocketTask === task
    }
}

// MARK: - Realtime Session Callbacks

/// Media and barge-in callbacks invoked by `QwenRealtimeSessionController` for the local audio engine.
public struct QwenRealtimeCallbacks: Sendable {
    /// Invoked whenever the server streams a decoded 24kHz mono PCM16 audio chunk for playback.
    /// Returns `true` when the local audio engine actually scheduled playback (or `false` when suppressed/muted).
    public var onAudioDelta: (@Sendable (Data) async -> Bool)?
    /// Invoked immediately (<20ms) on `input_audio_buffer.speech_started` or user cancel to flush speaker audio.
    public var onBargeInFlushAudio: (@Sendable () async -> Void)?
    /// Invoked when the underlying WebSocket transport connects or disconnects.
    public var onConnectionStateChanged: (@Sendable (Bool) async -> Void)?

    public init(
        onAudioDelta: (@Sendable (Data) async -> Bool)? = nil,
        onBargeInFlushAudio: (@Sendable () async -> Void)? = nil,
        onConnectionStateChanged: (@Sendable (Bool) async -> Void)? = nil
    ) {
        self.onAudioDelta = onAudioDelta
        self.onBargeInFlushAudio = onBargeInFlushAudio
        self.onConnectionStateChanged = onConnectionStateChanged
    }
}
