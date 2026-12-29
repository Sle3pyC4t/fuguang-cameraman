import CoreGraphics
import Foundation
import ImageIO
import FuguangCore
import UniformTypeIdentifiers

public enum CreativeAITestSuite {
    public static func runAll(_ runner: inout TestRunner) async {
        await runner.runAsync("DeepSeekClientTests.generateColorRecipeWithThinkingEnabledOmitsTemperatureAndUses1024px") {
            let capturedBody = AILockedBox<Data?>(nil)
            let recipeJSON = """
            {
              "styleName": "富士 Classic Chrome 蓝调",
              "explanation": "压低高光霓虹保留色彩层次",
              "global": {
                "exposure": 9.5,
                "contrast": 1.08,
                "highlights": -0.45,
                "shadows": 0.30,
                "temperatureDelta": -280
              },
              "geometry": {
                "straightenDegrees": -1.4,
                "aspectRatio": "16:9",
                "cropCenterOffset": { "x": 0.0, "y": -0.04 },
                "cropScale": 0.05
              }
            }
            """

            let (client, host, _) = AITestHelpers.makeMockClient(pathPrefix: "/v1") { request, body in
                capturedBody.set(body)
                try assertEqual(request.url?.path, "/v1/chat/completions")
                return try AITestHelpers.makeChatCompletionResponse(
                    content: recipeJSON,
                    reasoningContent: "Checking highlight clipping...",
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let inputImage = try AITestHelpers.makeSyntheticPNGData(width: 1500, height: 3000)
            let recipe = try await client.generateColorRecipe(
                imageData: inputImage,
                telemetry: .neutral,
                userIntent: "电影感胶片色调",
                enableThinking: true
            )

            let bodyData = try assertNotNil(capturedBody.get())
            let jsonObj = try assertNotNil(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            try assertEqual(jsonObj["model"] as? String, "deepseek-flash")
            try assertEqual(jsonObj["max_tokens"] as? Int, 1200)
            try assertNil(jsonObj["temperature"], "temperature must be omitted when thinking is enabled")

            let thinking = try assertNotNil(jsonObj["thinking"] as? [String: Any])
            try assertEqual(thinking["type"] as? String, "enabled")
            try assertEqual(thinking["reasoning_effort"] as? String, "low")

            let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
            guard case .parts(let parts) = decodedReq.messages[1].content,
                  case .imageURL(let imageURL) = parts[1] else {
                try fail("Expected multimodal image part")
            }
            try assertEqual(imageURL.detail, .auto)
            let dims = try assertNotNil(AITestHelpers.imageDimensions(fromJPEGDataURI: imageURL.url))
            try assertEqual(dims.0, 512)
            try assertEqual(dims.1, 1024)

            try assertEqual(recipe.global.exposure, 3.0, accuracy: 0.0001)
            try assertEqual(recipe.geometry.aspectRatio, .ratio16x9)
            try assertEqual(recipe.geometry.cropScale, 0.25, accuracy: 0.0001)
            let reasoning = await client.lastReasoningContent
            try assertEqual(reasoning, "Checking highlight clipping...")
        }

        await runner.runAsync("DeepSeekClientTests.generateColorRecipeWithThinkingDisabledSetsFastModeAndTemp") {
            let capturedBody = AILockedBox<Data?>(nil)
            let (client, host, _) = AITestHelpers.makeMockClient { request, body in
                capturedBody.set(body)
                return try AITestHelpers.makeChatCompletionResponse(
                    content: #"{"styleName":"Fast Clean","global":{"contrast":1.05}}"#,
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let inputImage = try AITestHelpers.makeSyntheticPNGData(width: 600, height: 400)
            let recipe = try await client.generateColorRecipe(
                imageData: inputImage,
                telemetry: nil,
                userIntent: nil,
                enableThinking: false
            )

            let bodyData = try assertNotNil(capturedBody.get())
            let jsonObj = try assertNotNil(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            let thinking = try assertNotNil(jsonObj["thinking"] as? [String: Any])
            try assertEqual(thinking["type"] as? String, "disabled")
            try assertNil(thinking["reasoning_effort"])
            try assertEqual(try assertNotNil(jsonObj["temperature"] as? Double), 0.2, accuracy: 0.0001)
            try assertEqual(recipe.global.contrast, 1.05, accuracy: 0.0001)
            try assertEqual(recipe.splitTone, .identity)
        }

        await runner.runAsync("DeepSeekClientTests.refineColorRecipeDoesNotResendImageAndPreservesHistory") {
            let capturedBody = AILockedBox<Data?>(nil)
            let baseline = ColorRecipe(
                styleName: "日落暖金",
                explanation: "暖金高光",
                global: GlobalAdjustments(exposure: -0.1, contrast: 1.08, shadows: 0.20),
                film: FilmAdjustments(grainAmount: 0.24, grainSize: 1.1, halationAmount: 0.20, vignetteIntensity: 0.25)
            )
            let refinedJSON = """
            {
              "styleName": "日落暖金（微调）",
              "explanation": "暗部提亮且颗粒减半",
              "global": { "exposure": -0.1, "contrast": 1.08, "shadows": 0.45 },
              "film": { "grainAmount": 0.12, "grainSize": 1.1, "halationAmount": 0.20, "vignetteIntensity": 0.25 }
            }
            """

            let (client, host, _) = AITestHelpers.makeMockClient { request, body in
                capturedBody.set(body)
                return try AITestHelpers.makeChatCompletionResponse(content: refinedJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let history: [ChatTurnDTO] = [
                ChatTurnDTO(role: .user, text: "调成温暖电影感"),
                ChatTurnDTO(role: .assistant, text: "已生成日落暖金配方", resultingRecipe: baseline)
            ]

            let refined = try await client.refineColorRecipe(
                currentRecipe: baseline,
                conversationHistory: history,
                userIntent: "暗部再亮一点，颗粒减半",
                enableThinking: true
            )

            let bodyData = try assertNotNil(capturedBody.get())
            let bodyString = try assertNotNil(String(data: bodyData, encoding: .utf8))
            try assertFalse(bodyString.contains("image_url"))
            try assertFalse(bodyString.contains("data:image/jpeg;base64"))

            let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
            try assertEqual(decodedReq.thinking, .enabled(effort: .low))
            try assertNil(decodedReq.temperature)
            try assertEqual(decodedReq.maxTokens, 1200)
            try assertEqual(decodedReq.messages.count, 4)
            for msg in decodedReq.messages {
                if case .parts = msg.content {
                    try fail("Multi-turn refinement must not include multimodal image parts")
                }
            }
            try assertEqual(refined.global.shadows, 0.45, accuracy: 0.0001)
            try assertEqual(refined.film.grainAmount, 0.12, accuracy: 0.0001)
        }

        await runner.runAsync("DeepSeekClientTests.selectBestBurstShotSendsAllFramesAndValidatesBounds") {
            let capturedBody = AILockedBox<Data?>(nil)
            let burstJSON = """
            {
              "bestIndex": 99,
              "summary": "第 3 张最清晰自然",
              "rankings": [
                { "index": 2, "score": 94, "note": "眼神自然、焦点锐利" },
                { "index": 0, "score": 78, "note": "略微闭眼" },
                { "index": 1, "score": 71, "note": "手部动态模糊" },
                { "index": 5, "score": 99, "note": "幻觉索引应被过滤" }
              ]
            }
            """

            let (client, host, _) = AITestHelpers.makeMockClient { request, body in
                capturedBody.set(body)
                return try AITestHelpers.makeChatCompletionResponse(content: burstJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let img = try AITestHelpers.makeSyntheticPNGData(width: 1200, height: 800)
            let result = try await client.selectBestBurstShot(
                images: [img, img, img],
                userIntent: "选表情最自然的一张"
            )

            let bodyData = try assertNotNil(capturedBody.get())
            let jsonObj = try assertNotNil(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            try assertEqual(jsonObj["max_tokens"] as? Int, 800)
            try assertNil(jsonObj["temperature"])

            let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
            guard case .parts(let parts) = decodedReq.messages[1].content else {
                try fail("Expected multimodal parts for burst selection")
            }
            let imageParts = parts.compactMap { part -> DeepSeekImageURL? in
                if case .imageURL(let url) = part { return url }
                return nil
            }
            try assertEqual(imageParts.count, 3)
            for imagePart in imageParts {
                try assertEqual(imagePart.detail, .low)
                let dims = try assertNotNil(AITestHelpers.imageDimensions(fromJPEGDataURI: imagePart.url))
                try assertEqual(max(dims.0, dims.1), 512)
            }

            try assertEqual(result.bestIndex, 2)
            try assertEqual(result.rankings.count, 3)
            try assertEqual(result.rankings.first?.index, 2)
            try assertEqual(result.rankings.first?.score, 94)
        }

        await runner.runAsync("DeepSeekClientTests.selectBestBurstShotRejectsInvalidImageCount") {
            let (client, host, _) = AITestHelpers.makeMockClient { _, _ in
                try fail("Network should not be invoked for invalid burst count")
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let img = try AITestHelpers.makeSyntheticPNGData(width: 200, height: 200)
            try await assertThrowsAsync {
                _ = try await client.selectBestBurstShot(images: [img], userIntent: nil)
            } errorHandler: { error in
                guard case DeepSeekError.invalidRequest = error else {
                    try fail("Expected invalidRequest, got \(error)")
                }
            }
            try await assertThrowsAsync {
                _ = try await client.selectBestBurstShot(images: Array(repeating: img, count: 7), userIntent: nil)
            } errorHandler: { error in
                guard case DeepSeekError.invalidRequest = error else {
                    try fail("Expected invalidRequest, got \(error)")
                }
            }
        }

        await runner.runAsync("DeepSeekClientTests.markdownWrappedAndThinkPrefixedJSONRecovery") {
            let messyResponse = """
            <think>Evaluating sunset lighting and framing...</think>
            Here is your photography direction:
            ```json
            {
              "sceneType": "golden_hour",
              "compositionScore": 72,
              "tip": "保留 {金色} \\"暖光\\" 剪影",
              "hardware": { "mode": "autoWithBias", "evBias": -0.3 }
            }
            ```
            Hope this helps!
            """

            let (client, host, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: messyResponse, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let img = try AITestHelpers.makeSyntheticPNGData(width: 400, height: 300)
            let decision = try await client.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )

            try assertEqual(decision.sceneType, "golden_hour")
            try assertEqual(decision.compositionScore, 72)
            try assertEqual(decision.tip, #"保留 {金色} "暖光" 剪影"#)
            try assertEqual(decision.hardware.evBias, -0.3)
        }

        runner.run("DeepSeekClientTests.jsonSanitizerRejectsMalformedAndEmptyStrings") {
            try assertThrows(try JSONSanitizer.extractJSONObjectString(from: "   \n  ")) { error in
                try assertEqual(error as? JSONSanitizerError, .emptyInput)
            }
            try assertThrows(try JSONSanitizer.extractJSONObjectString(from: "No JSON here at all")) { error in
                try assertEqual(error as? JSONSanitizerError, .noJSONObjectFound)
            }
            try assertThrows(try JSONSanitizer.extractJSONObjectString(from: #"{"unclosed": true"#)) { error in
                try assertEqual(error as? JSONSanitizerError, .unbalancedBraces)
            }
        }

        await runner.runAsync("DeepSeekClientTests.httpErrorMapping401And429And500") {
            let img = try AITestHelpers.makeSyntheticPNGData(width: 300, height: 200)

            let (client401, host401, _) = AITestHelpers.makeMockClient { request, _ in
                let body = #"{"error":{"message":"Invalid API key","code":"invalid_api_key"}}"#.data(using: .utf8)!
                let http = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
                return (http, body)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host401) }
            try await assertThrowsAsync {
                _ = try await client401.testConnection()
            } errorHandler: { error in
                try assertEqual(error as? DeepSeekError, .unauthorized(message: "Invalid API key"))
            }

            let (client429, host429, _) = AITestHelpers.makeMockClient { request, _ in
                let body = #"{"error":{"message":"Rate limit reached","code":429}}"#.data(using: .utf8)!
                let http = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 429,
                    httpVersion: nil,
                    headerFields: ["Retry-After": "15"]
                )!
                return (http, body)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host429) }
            try await assertThrowsAsync {
                _ = try await client429.analyzeViewfinder(
                    imageData: img,
                    telemetry: .neutral,
                    capabilities: .iPhone16Main,
                    userIntent: nil
                )
            } errorHandler: { error in
                try assertEqual(error as? DeepSeekError, .rateLimited(retryAfterSeconds: 15, message: "Rate limit reached"))
            }

            let (client500, host500, _) = AITestHelpers.makeMockClient { request, _ in
                let body = #"{"error":{"message":"Upstream inference overloaded"}}"#.data(using: .utf8)!
                let http = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (http, body)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host500) }
            try await assertThrowsAsync {
                _ = try await client500.generateColorRecipe(
                    imageData: img,
                    telemetry: nil,
                    userIntent: nil,
                    enableThinking: false
                )
            } errorHandler: { error in
                try assertEqual(error as? DeepSeekError, .serverError(statusCode: 500, message: "Upstream inference overloaded"))
            }
        }

        await runner.runAsync("DeepSeekClientTests.missingAPIKeyThrowsAndSecretStoreWorks") {
            let (emptyClient, emptyHost, _) = AITestHelpers.makeMockClient(apiKey: "   ") { _, _ in
                try fail("Network should not be invoked when API key is missing")
            }
            defer { AIMockURLProtocol.unregisterHandler(for: emptyHost) }

            try await assertThrowsAsync {
                _ = try await emptyClient.testConnection()
            } errorHandler: { error in
                try assertEqual(error as? DeepSeekError, .missingAPIKey)
            }

            let host = "mock-\(UUID().uuidString.lowercased()).deepseek.test"
            AIMockURLProtocol.registerHandler(for: host) { request, _ in
                try assertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-from-keychain")
                return try AITestHelpers.makeChatCompletionResponse(content: #"{"ok": true}"#, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let store = InMemorySecretStore()
            try store.saveDeepSeekAPIKey("sk-from-keychain")
            let sessionConfig = URLSessionConfiguration.ephemeral
            sessionConfig.protocolClasses = [AIMockURLProtocol.self]
            let client = DeepSeekClient(
                secretStore: store,
                configuration: DeepSeekConfiguration(baseURL: URL(string: "https://\(host)")!),
                session: URLSession(configuration: sessionConfig)
            )
            let ok = try await client.testConnection()
            try assertTrue(ok)
        }

        runner.run("DeepSeekClientTests.imageEncoderResizingDimensionsAndNoUpscaling") {
            let landscapePNG = try AITestHelpers.makeSyntheticPNGData(width: 2000, height: 1000)
            let landscapeResult = try ImageEncoder.encode(imageData: landscapePNG, preset: .viewfinder)
            try assertEqual(landscapeResult.width, 512)
            try assertEqual(landscapeResult.height, 256)
            try assertTrue(landscapeResult.dataURI.hasPrefix("data:image/jpeg;base64,"))
            try assertFalse(landscapeResult.jpegData.isEmpty)

            let portraitPNG = try AITestHelpers.makeSyntheticPNGData(width: 1500, height: 3000)
            let portraitResult = try ImageEncoder.encode(imageData: portraitPNG, preset: .darkroom)
            try assertEqual(portraitResult.width, 512)
            try assertEqual(portraitResult.height, 1024)

            let smallPNG = try AITestHelpers.makeSyntheticPNGData(width: 320, height: 240)
            let smallResult = try ImageEncoder.encode(imageData: smallPNG, preset: .viewfinder)
            try assertEqual(smallResult.width, 320)
            try assertEqual(smallResult.height, 240)

            try assertThrows(try ImageEncoder.encode(imageData: Data("not-an-image".utf8), preset: .viewfinder)) { error in
                try assertEqual(error as? ImageEncoderError, .invalidImageData)
            }
        }

        runner.run("DeepSeekClientTests.configurationURLResolutionAndValidation") {
            try assertEqual(
                try DeepSeekConfiguration().chatCompletionsURL().absoluteString,
                "https://api.deepseek.com/chat/completions"
            )
            try assertEqual(
                try DeepSeekConfiguration(baseURL: URL(string: "https://api.deepseek.com/")!).chatCompletionsURL().absoluteString,
                "https://api.deepseek.com/chat/completions"
            )
            try assertEqual(
                try DeepSeekConfiguration(baseURL: URL(string: "https://proxy.example.com/v1/")!).chatCompletionsURL().absoluteString,
                "https://proxy.example.com/v1/chat/completions"
            )
            try assertEqual(
                try DeepSeekConfiguration(baseURL: URL(string: "https://api.deepseek.com/chat/completions")!).chatCompletionsURL().absoluteString,
                "https://api.deepseek.com/chat/completions"
            )
            let invalidScheme = DeepSeekConfiguration(baseURL: URL(string: "ftp://api.deepseek.com")!)
            try assertThrows(try invalidScheme.chatCompletionsURL()) { error in
                guard case DeepSeekError.invalidBaseURL = error else {
                    try fail("Expected invalidBaseURL, got \(error)")
                }
            }
        }

        runner.run("DeepSeekClientTests.jsonSanitizerHandlesBOMProseBracesAndEscapedBackslashes") {
            let input = "\u{FEFF}Note {draft}: {\"tip\": \"end slash \\\\\", \"nested\": {\"ok\": true}} trailing"
            let extracted = try JSONSanitizer.extractJSONObjectString(from: input)
            try assertEqual(extracted, #"{"tip": "end slash \\", "nested": {"ok": true}}"#)

            let data = try JSONSanitizer.extractJSONObjectData(from: input)
            let dict = try assertNotNil(JSONSerialization.jsonObject(with: data) as? [String: Any])
            try assertEqual(dict["tip"] as? String, #"end slash \"#)
        }

        await runner.runAsync("DeepSeekClientTests.timeoutEmptyResponseMalformedPayloadAndEmptyRefinementErrors") {
            let img = try AITestHelpers.makeSyntheticPNGData(width: 240, height: 180)

            let (timeoutClient, timeoutHost, _) = AITestHelpers.makeMockClient { _, _ in
                throw URLError(.timedOut)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: timeoutHost) }
            try await assertThrowsAsync {
                _ = try await timeoutClient.analyzeViewfinder(
                    imageData: img,
                    telemetry: .neutral,
                    capabilities: .iPhone16Main,
                    userIntent: nil
                )
            } errorHandler: { error in
                try assertEqual(error as? DeepSeekError, .timeout)
            }

            let (emptyClient, emptyHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: "   ", url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: emptyHost) }
            try await assertThrowsAsync {
                _ = try await emptyClient.generateColorRecipe(
                    imageData: img,
                    telemetry: nil,
                    userIntent: nil,
                    enableThinking: false
                )
            } errorHandler: { error in
                try assertEqual(error as? DeepSeekError, .emptyResponse)
            }

            let (garbageClient, garbageHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: "Sorry, cannot help.", url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: garbageHost) }
            try await assertThrowsAsync {
                _ = try await garbageClient.analyzeViewfinder(
                    imageData: img,
                    telemetry: .neutral,
                    capabilities: .iPhone16Main,
                    userIntent: nil
                )
            } errorHandler: { error in
                guard case DeepSeekError.invalidJSON = error else {
                    try fail("Expected invalidJSON, got \(error)")
                }
            }

            try await assertThrowsAsync {
                _ = try await garbageClient.refineColorRecipe(
                    currentRecipe: .identity,
                    conversationHistory: [],
                    userIntent: "   \n  ",
                    enableThinking: true
                )
            } errorHandler: { error in
                guard case DeepSeekError.invalidRequest = error else {
                    try fail("Expected invalidRequest, got \(error)")
                }
            }
        }

        runner.run("DeepSeekClientTests.imageEncoderAppliesEXIFOrientation") {
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
            let context = try assertNotNil(CGContext(
                data: nil,
                width: 1600,
                height: 800,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ))
            context.setFillColor(red: 0.2, green: 0.6, blue: 0.8, alpha: 1.0)
            context.fill(CGRect(x: 0, y: 0, width: 1600, height: 800))
            let cgImage = try assertNotNil(context.makeImage())

            let orientedJPEG = NSMutableData()
            let dest = try assertNotNil(CGImageDestinationCreateWithData(
                orientedJPEG as CFMutableData,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ))
            let props: [CFString: Any] = [
                kCGImagePropertyOrientation: 6,
                kCGImageDestinationLossyCompressionQuality: 0.9
            ]
            CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
            try assertTrue(CGImageDestinationFinalize(dest))

            let encoded = try ImageEncoder.encode(imageData: orientedJPEG as Data, preset: .viewfinder)
            try assertEqual(encoded.width, 256)
            try assertEqual(encoded.height, 512)
        }

        await runner.runAsync("DeepSeekClientTests.runtimeConfigurationAndAPIKeyUpdate") {
            let capturedAuth = AILockedBox<String?>(nil)
            let capturedModel = AILockedBox<String?>(nil)

            let (client, host, baseURL) = AITestHelpers.makeMockClient(apiKey: "sk-initial") { request, body in
                capturedAuth.set(request.value(forHTTPHeaderField: "Authorization"))
                if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    capturedModel.set(obj["model"] as? String)
                }
                return try AITestHelpers.makeChatCompletionResponse(content: #"{"ok":true}"#, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            await client.updateAPIKey("sk-updated-live")
            await client.updateConfiguration(DeepSeekConfiguration(baseURL: baseURL, model: "deepseek-flash-custom"))

            let ok = try await client.testConnection()
            try assertTrue(ok)
            try assertEqual(capturedAuth.get(), "Bearer sk-updated-live")
            try assertEqual(capturedModel.get(), "deepseek-flash-custom")
        }

        runner.run("DeepSeekClientTests.deepSeekErrorDescriptionsArePlainChinese") {
            try assertEqual(DeepSeekError.missingAPIKey.errorDescription, "请先在设置中填写 AI 密钥")
            try assertEqual(DeepSeekError.unauthorized(message: "Invalid").errorDescription, "AI 密钥无效，请在设置中检查")
            try assertEqual(DeepSeekError.networkError("offline").errorDescription, "当前无网络，滤镜和拍照仍可正常使用")
            try assertEqual(DeepSeekError.timeout.errorDescription, "AI 响应超时，再点一下试试")
            try assertEqual(
                DeepSeekError.rateLimited(retryAfterSeconds: nil, message: nil).errorDescription,
                "请求太频繁了，稍等几秒再试"
            )
            try assertEqual(
                DeepSeekError.rateLimited(retryAfterSeconds: 15, message: "429").errorDescription,
                "请求太频繁了，请 15 秒后再试"
            )
            try assertEqual(DeepSeekError.emptyResponse.errorDescription, "AI 这次没看清画面，再试一次")
            try assertEqual(DeepSeekError.invalidJSON(rawContent: "{", reason: "bad").errorDescription, "AI 这次没看清画面，再试一次")
            try assertEqual(DeepSeekError.decodingFailed(rawContent: "{}", reason: "type").errorDescription, "AI 这次没看清画面，再试一次")

            let allErrors: [DeepSeekError] = [
                .missingAPIKey,
                .invalidBaseURL("bad://url"),
                .invalidRequest("empty"),
                .imageEncodingFailed("bad image"),
                .cancelled,
                .timeout,
                .networkError("NSURLErrorNotConnectedToInternet"),
                .unauthorized(message: "401 invalid_api_key"),
                .forbidden(message: "403 forbidden"),
                .rateLimited(retryAfterSeconds: 10, message: "429"),
                .serverError(statusCode: 500, message: "Internal Server Error"),
                .httpError(statusCode: 400, message: "Bad Request"),
                .emptyResponse,
                .invalidJSON(rawContent: "", reason: "Unexpected EOF"),
                .decodingFailed(rawContent: "", reason: "Key not found")
            ]
            let bannedRawTerms = ["DeepSeek", "HTTP", "JSON", "API key", "401", "429", "500", "timeout", "NSURLError"]
            for err in allErrors {
                let text = err.errorDescription ?? ""
                try assertFalse(text.isEmpty)
                for raw in bannedRawTerms {
                    try assertFalse(
                        text.localizedCaseInsensitiveContains(raw),
                        "DeepSeekError leaked raw term '\(raw)': \(text)"
                    )
                }
            }
        }

        await runner.runAsync("DeepSeekClientTests.v30ProtocolBContactSheetWirePayloadAndFallbackGuarantee") {
            let capturedBody = AILockedBox<Data?>(nil)
            let contactSheetJSON = """
            {
              "curatorNote": "同一瞬间洗出三种胶片味道",
              "variants": [
                {
                  "id": "v1_narrative",
                  "title": "境一 · 午后胶片",
                  "subtitle": "温暖通透，留住轻松呼吸感",
                  "aspectBadge": "3:2",
                  "recipe": {
                    "styleName": "午后胶片",
                    "explanation": "暖润柔和自然",
                    "global": { "exposure": 0.1, "contrast": 1.04, "highlights": -0.15, "shadows": 0.15 },
                    "film": { "grainAmount": 0.12, "halationAmount": 0.10, "lutID": "kodak_portra_400", "lutIntensity": 0.9 },
                    "local": { "subjectExposure": 0.25, "backgroundExposure": -0.15, "skyExposure": -0.20 },
                    "geometry": { "straightenDegrees": -1.5, "aspectRatio": "3:2", "cropScale": 0.94 }
                  }
                },
                {
                  "id": "v2_cinema",
                  "title": "境二 · 银幕宽画",
                  "subtitle": "宽银幕青橙光影",
                  "aspectBadge": "2.39:1",
                  "recipe": {
                    "styleName": "银幕宽画",
                    "explanation": "压暗四周更有故事感",
                    "global": { "exposure": -0.15, "contrast": 1.08, "temperatureDelta": -180 },
                    "film": { "grainAmount": 0.16, "halationAmount": 0.26, "lutID": "cinestill_800t", "lutIntensity": 0.92 },
                    "geometry": { "straightenDegrees": 0.0, "aspectRatio": "2.39:1", "cropScale": 0.86 }
                  }
                },
                {
                  "id": "v3_gallery",
                  "title": "三分法构图高光",
                  "subtitle": "调低ISO曝光和色温",
                  "aspectBadge": "构图",
                  "recipe": {
                    "styleName": "黑白胶片",
                    "explanation": "明暗纯粹",
                    "global": { "exposure": 9.9, "contrast": 1.12 },
                    "film": { "grainAmount": 0.20, "lutID": "fake_hallucinated_lut", "lutIntensity": 1.5 },
                    "geometry": { "straightenDegrees": 0.0, "aspectRatio": "4:5", "cropScale": 0.88 }
                  }
                }
              ]
            }
            """

            let (client, host, _) = AITestHelpers.makeMockClient { request, body in
                capturedBody.set(body)
                return try AITestHelpers.makeChatCompletionResponse(
                    content: contactSheetJSON,
                    reasoningContent: "Composing 3 radically distinct darkroom interpretations.",
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let protoClient: any DeepSeekClientProtocol = client
            let inputImage = try AITestHelpers.makeSyntheticPNGData(width: 2400, height: 1600)
            let baseRecipe = ColorRecipe(
                styleName: "基础调色",
                geometry: GeometryAdjustments(straightenDegrees: -1.8)
            )
            let result = try await protoClient.generateMasterContactSheet(
                imageData: inputImage,
                telemetry: .neutral,
                masks: ["subject", "sky", "background"],
                baseRecipe: baseRecipe
            )

            let bodyData = try assertNotNil(capturedBody.get())
            let jsonObj = try assertNotNil(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            try assertEqual(jsonObj["model"] as? String, "deepseek-flash")
            try assertNil(jsonObj["temperature"])
            try assertEqual(jsonObj["max_tokens"] as? Int, 2800)
            let thinking = try assertNotNil(jsonObj["thinking"] as? [String: Any])
            try assertEqual(thinking["type"] as? String, "enabled")
            try assertEqual(thinking["reasoning_effort"] as? String, "low")
            let responseFormat = try assertNotNil(jsonObj["response_format"] as? [String: Any])
            try assertEqual(responseFormat["type"] as? String, "json_object")

            let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
            guard case .parts(let parts) = decodedReq.messages[1].content,
                  case .text(let userText) = parts[0],
                  case .imageURL(let imageURL) = parts[1] else {
                try fail("Expected multimodal parts for Contact Sheet")
            }
            try assertEqual(imageURL.detail, .auto)
            let dims = try assertNotNil(AITestHelpers.imageDimensions(fromJPEGDataURI: imageURL.url))
            try assertEqual(max(dims.0, dims.1), 1024)
            try assertTrue(userText.contains("subject"))
            try assertTrue(userText.contains("sky"))
            try assertTrue(userText.contains("Current base ColorRecipe"))
            try assertTrue(userText.contains("基础调色"))

            try assertEqual(result.variants.count, 3)
            try assertEqual(result.variants[0].recipe.film.lutID, "kodak_portra_400")
            try assertEqual(result.variants[1].recipe.geometry.aspectRatio, .ratio239x100)
            try assertEqual(result.variants[2].recipe.global.exposure, 3.0, accuracy: 0.0001)
            try assertNil(result.variants[2].recipe.film.lutID)
            try assertEqual(result.variants[2].aspectBadge, "4:5")
            try assertFalse(PromptBuilder.containsBannedJargon(result.variants[2].title))
            try assertFalse(PromptBuilder.containsBannedJargon(result.variants[2].subtitle))

            let partialJSON = """
            {
              "curatorNote": "曝光和三分法构图不错",
              "variants": [
                {
                  "id": "v1_narrative",
                  "title": "境一 · 街头纪实",
                  "subtitle": "克制真实",
                  "aspectBadge": "3:2",
                  "recipe": {
                    "styleName": "街头纪实",
                    "film": { "lutID": "fuji_classic_chrome", "lutIntensity": 0.9 },
                    "geometry": { "aspectRatio": "3:2", "cropScale": 0.95 }
                  }
                }
              ]
            }
            """
            let (partialClient, partialHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: partialJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: partialHost) }

            let filled = try await partialClient.generateMasterContactSheet(
                imageData: inputImage,
                telemetry: .neutral,
                masks: [],
                baseRecipe: baseRecipe
            )
            try assertEqual(filled.variants.count, 3)
            try assertEqual(Set(filled.variants.map(\.id)).count, 3)
            try assertEqual(Set(filled.variants.compactMap(\.recipe.film.lutID)).count, 3)
            try assertEqual(filled.variants[1].recipe.geometry.straightenDegrees, -1.8, accuracy: 0.0001)
            try assertFalse(PromptBuilder.containsBannedJargon(filled.curatorNote))
        }

        await runner.runAsync("DeepSeekClientTests.v30ProtocolDFilmDNAWirePayloadNormalizationAndConversion") {
            let capturedBody = AILockedBox<Data?>(nil)
            let rawDNAJSON = """
            {
              "id": "hongkong_midnight",
              "lutID": "bad_prefix_800t",
              "name": "三分法高光ISO胶片卷超级无敌长名字",
              "usageNote": "调高快门和色温适合雨夜",
              "swatches": [
                { "r": 0.08, "g": 0.24, "b": 0.28 }
              ],
              "redBand":    { "hueShiftDegrees": 120, "saturationDelta": 2.0, "luminanceDelta": -1.5 },
              "orangeBand": { "hueShiftDegrees": -4, "saturationDelta": 0.14, "luminanceDelta": 0.05 },
              "yellowBand": { "hueShiftDegrees": -12, "saturationDelta": -0.10, "luminanceDelta": 0.02 },
              "greenBand":  { "hueShiftDegrees": 20, "saturationDelta": -0.20, "luminanceDelta": -0.05 },
              "cyanBand":   { "hueShiftDegrees": -8, "saturationDelta": 0.24, "luminanceDelta": 0.04 },
              "blueBand":   { "hueShiftDegrees": -14, "saturationDelta": 0.12, "luminanceDelta": -0.06 },
              "skinProtection": 1.8,
              "contrast": 4.5,
              "pivot": 0.44,
              "toeLift": 0.50,
              "shoulderRoll": 0.80,
              "isMonochrome": false,
              "monochromeWeights": { "r": 0.4, "g": 0.6, "b": 0.0 },
              "shadowTintHue": 195,
              "shadowTintSat": 0.90,
              "highlightTintHue": 36,
              "highlightTintSat": 0.18,
              "halation": 3.0,
              "grain": 1.2,
              "vignette": 0.9,
              "preferredEVBias": -4.0,
              "preferredOpticalIntent": "starburst"
            }
            """

            let (client, host, _) = AITestHelpers.makeMockClient { request, body in
                capturedBody.set(body)
                return try AITestHelpers.makeChatCompletionResponse(
                    content: rawDNAJSON,
                    reasoningContent: "Deconstructing cyan shadow split-tone and amber tungsten highlights.",
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let inputImage = try AITestHelpers.makeSyntheticPNGData(width: 2048, height: 1536)
            let dna = try await client.extractFilmDNA(referenceImageData: inputImage)

            let bodyData = try assertNotNil(capturedBody.get())
            let jsonObj = try assertNotNil(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            try assertEqual(jsonObj["model"] as? String, "deepseek-flash")
            try assertNil(jsonObj["temperature"])
            try assertEqual(jsonObj["max_tokens"] as? Int, 1600)
            let thinking = try assertNotNil(jsonObj["thinking"] as? [String: Any])
            try assertEqual(thinking["type"] as? String, "enabled")
            try assertEqual(thinking["reasoning_effort"] as? String, "low")
            let responseFormat = try assertNotNil(jsonObj["response_format"] as? [String: Any])
            try assertEqual(responseFormat["type"] as? String, "json_object")

            let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
            guard case .parts(let parts) = decodedReq.messages[1].content,
                  case .imageURL(let imageURL) = parts[1] else {
                try fail("Expected multimodal parts for Film DNA extraction")
            }
            try assertEqual(imageURL.detail, .auto)
            let dims = try assertNotNil(AITestHelpers.imageDimensions(fromJPEGDataURI: imageURL.url))
            try assertEqual(max(dims.0, dims.1), 1024)

            try assertTrue(dna.lutID.hasPrefix("dna_") && dna.lutID.count > 4)
            try assertEqual(dna.swatches.count, 3)
            try assertFalse(PromptBuilder.containsBannedJargon(dna.name))
            try assertLessThanOrEqual(dna.name.count, 12)
            try assertFalse(PromptBuilder.containsBannedJargon(dna.usageNote))
            try assertLessThanOrEqual(dna.usageNote.count, 20)
            try assertEqual(dna.redBand.hueShiftDegrees, 35.0, accuracy: 0.0001)
            try assertEqual(dna.redBand.saturationDelta, 0.65, accuracy: 0.0001)
            try assertEqual(dna.redBand.luminanceDelta, -0.35, accuracy: 0.0001)
            try assertEqual(dna.skinProtection, 1.0, accuracy: 0.0001)
            try assertEqual(dna.contrast, 1.45, accuracy: 0.0001)
            try assertEqual(dna.toeLift, 0.10, accuracy: 0.0001)
            try assertEqual(dna.shoulderRoll, 0.35, accuracy: 0.0001)
            try assertEqual(dna.shadowTintSat, 0.45, accuracy: 0.0001)
            try assertEqual(dna.halation, 0.60, accuracy: 0.0001)
            try assertEqual(dna.grain, 0.35, accuracy: 0.0001)
            try assertEqual(dna.vignette, 0.40, accuracy: 0.0001)
            try assertEqual(dna.preferredEVBias, -1.2, accuracy: 0.0001)
            try assertEqual(dna.preferredOpticalIntent, .starburst)
            try assertEqual(dna.monochromeWeights.r + dna.monochromeWeights.g + dna.monochromeWeights.b, 1.0, accuracy: 0.0001)

            let recipe = dna.toColorRecipe()
            try assertEqual(recipe.film.lutID, dna.lutID)
            let registeredID = FilmLUTEngine.compileAndRegisterFilmDNA(dna)
            try assertEqual(registeredID, dna.lutID)
            try assertTrue(FilmLUTEngine.isLUTRegistered(id: dna.lutID))

            let collidingJSON = rawDNAJSON.replacingOccurrences(of: "bad_prefix_800t", with: "dna_neon_800t")
            let (collidingClient, collidingHost, _) = AITestHelpers.makeMockClient { request, _ in
                return try AITestHelpers.makeChatCompletionResponse(content: collidingJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: collidingHost) }

            let stockA = try await collidingClient.extractFilmDNA(referenceImageData: inputImage)
            let stockB = try await collidingClient.extractFilmDNA(referenceImageData: inputImage)
            try assertNotEqual(stockA.id, stockB.id)
            try assertNotEqual(stockA.lutID, stockB.lutID)
            try assertNotEqual(stockA.lutID, "dna_neon_800t")
            try assertNotEqual(stockB.lutID, "dna_neon_800t")
            try assertTrue(stockA.lutID.hasPrefix("dna_") && stockB.lutID.hasPrefix("dna_"))
        }

    }
}
