import CoreGraphics
import Foundation
import ImageIO
import FuguangCore
import UniformTypeIdentifiers

// MARK: - Thread-Safe Mock URLProtocol for AITestSuite

internal final class AIMockHandlerRegistry: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, Data) async throws -> (HTTPURLResponse, Data)

    static let shared = AIMockHandlerRegistry()

    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]

    func register(host: String, handler: @escaping Handler) {
        lock.lock()
        handlers[host] = handler
        lock.unlock()
    }

    func unregister(host: String) {
        lock.lock()
        handlers.removeValue(forKey: host)
        lock.unlock()
    }

    func handler(for host: String?) -> Handler? {
        guard let host else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return handlers[host]
    }
}

internal final class AIMockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = AIMockHandlerRegistry.Handler

    static func registerHandler(for host: String, handler: @escaping Handler) {
        AIMockHandlerRegistry.shared.register(host: host, handler: handler)
    }

    static func unregisterHandler(for host: String) {
        AIMockHandlerRegistry.shared.unregister(host: host)
    }

    private let taskLock = NSLock()
    private var activeTask: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let capturedRequest = request
        let bodyData = Self.extractBodyData(from: capturedRequest)
        guard let handler = AIMockHandlerRegistry.shared.handler(for: capturedRequest.url?.host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let (response, data) = try await handler(capturedRequest, bodyData)
                if Task.isCancelled {
                    self.client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
                    return
                }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            } catch is CancellationError {
                self.client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            } catch {
                self.client?.urlProtocol(self, didFailWithError: error)
            }
        }
        taskLock.lock()
        activeTask = task
        taskLock.unlock()
    }

    override func stopLoading() {
        taskLock.lock()
        let task = activeTask
        activeTask = nil
        taskLock.unlock()
        task?.cancel()
    }

    private static func extractBodyData(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
        }
        stream.open()
        defer { stream.close() }

        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }

        while stream.hasBytesAvailable {
            let readCount = stream.read(buffer, maxLength: bufferSize)
            if readCount > 0 {
                data.append(buffer, count: readCount)
            } else {
                break
            }
        }
        return data
    }
}

internal final class AILockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        self.storage = initial
    }

    func set(_ value: Value) {
        lock.lock()
        storage = value
        lock.unlock()
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

internal enum AITestHelpers {
    // MARK: - Helpers

    internal static func makeMockClient(
        apiKey: String? = "sk-test-fuguang-key",
        pathPrefix: String = "",
        handler: @escaping AIMockURLProtocol.Handler
    ) -> (DeepSeekClient, String, URL) {
        let host = "mock-\(UUID().uuidString.lowercased()).deepseek.test"
        AIMockURLProtocol.registerHandler(for: host, handler: handler)

        let baseURL = URL(string: "https://\(host)\(pathPrefix)")!
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [AIMockURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        let config = DeepSeekConfiguration(
            baseURL: baseURL,
            model: DeepSeekConfiguration.defaultModel
        )
        let client = DeepSeekClient(
            apiKey: apiKey,
            configuration: config,
            session: session
        )
        return (client, host, baseURL)
    }

    internal static func makeChatCompletionResponse(
        content: String,
        reasoningContent: String? = nil,
        statusCode: Int = 200,
        url: URL
    ) throws -> (HTTPURLResponse, Data) {
        let chatResponse = DeepSeekChatResponse(
            id: "chatcmpl-test-1",
            object: "chat.completion",
            created: 1_735_084_800,
            model: "deepseek-flash",
            choices: [
                .init(
                    index: 0,
                    message: .init(
                        role: "assistant",
                        content: content,
                        reasoningContent: reasoningContent
                    ),
                    finishReason: "stop"
                )
            ],
            usage: .init(promptTokens: 320, completionTokens: 140, totalTokens: 460)
        )
        let data = try JSONEncoder().encode(chatResponse)
        let http = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (http, data)
    }

    internal static func makeSyntheticPNGData(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw ImageEncoderError.resizeFailed
        }

        context.setFillColor(red: 0.85, green: 0.45, blue: 0.20, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.15, green: 0.35, blue: 0.75, alpha: 1.0)
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))

        guard let cgImage = context.makeImage() else {
            throw ImageEncoderError.resizeFailed
        }

        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageEncoderError.jpegEncodingFailed
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ImageEncoderError.jpegEncodingFailed
        }
        return output as Data
    }

    internal static func imageDimensions(fromJPEGDataURI uri: String) -> (Int, Int)? {
        let prefix = "data:image/jpeg;base64,"
        guard uri.hasPrefix(prefix) else { return nil }
        let base64 = String(uri.dropFirst(prefix.count))
        guard let data = Data(base64Encoded: base64),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return (image.width, image.height)
    }
}
