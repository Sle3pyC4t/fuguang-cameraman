import Foundation

extension DeepSeekClient {
    // MARK: - Protocol B (Initial): Darkroom Color Grading

    public func generateColorRecipe(
        imageData: Data,
        telemetry: CameraTelemetry? = nil,
        userIntent: String? = nil,
        enableThinking: Bool = true
    ) async throws -> ColorRecipe {
        try checkCancellation()

        let encoded = try encodeImage(imageData, preset: .darkroom)
        let messages = PromptBuilder.buildDarkroomInitialMessages(
            encodedImage: encoded,
            telemetry: telemetry,
            userIntent: userIntent
        )

        let thinking: DeepSeekThinkingConfig = enableThinking
            ? .enabled(effort: configuration.darkroomReasoningEffort)
            : .disabled
        let temperature: Double? = enableThinking ? nil : 0.2

        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: messages,
            thinking: thinking,
            temperature: temperature,
            maxTokens: 1200,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.darkroomTimeout
        )
        let decoded: ColorRecipe = try decodeSanitizedJSON(ColorRecipe.self, from: rawContent)
        return decoded.clamped()
    }

    // MARK: - Protocol B (Multi-turn): Darkroom Refinement (No Image Re-upload)

    public func refineColorRecipe(
        currentRecipe: ColorRecipe,
        conversationHistory: [ChatTurnDTO] = [],
        userIntent: String,
        enableThinking: Bool = true
    ) async throws -> ColorRecipe {
        try checkCancellation()

        let trimmedIntent = userIntent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIntent.isEmpty else {
            throw DeepSeekError.invalidRequest("Refinement instruction must not be empty.")
        }

        let messages = PromptBuilder.buildDarkroomRefinementMessages(
            currentRecipe: currentRecipe.clamped(),
            conversationHistory: conversationHistory,
            userIntent: trimmedIntent
        )

        let thinking: DeepSeekThinkingConfig = enableThinking
            ? .enabled(effort: configuration.darkroomReasoningEffort)
            : .disabled
        let temperature: Double? = enableThinking ? nil : 0.2

        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: messages,
            thinking: thinking,
            temperature: temperature,
            maxTokens: 1200,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.darkroomTimeout
        )
        let decoded: ColorRecipe = try decodeSanitizedJSON(ColorRecipe.self, from: rawContent)
        return decoded.clamped()
    }

    // MARK: - Protocol C: Burst Photo Selection

    public func selectBestBurstShot(
        images: [Data],
        userIntent: String? = nil
    ) async throws -> BurstSelectionResult {
        try checkCancellation()

        guard (2...6).contains(images.count) else {
            throw DeepSeekError.invalidRequest(
                "Burst selection requires between 2 and 6 images (received \(images.count))."
            )
        }

        var encodedImages: [EncodedImageResult] = []
        encodedImages.reserveCapacity(images.count)
        for imageData in images {
            try checkCancellation()
            encodedImages.append(try encodeImage(imageData, preset: .burst))
        }

        let messages = PromptBuilder.buildBurstSelectionMessages(
            encodedImages: encodedImages,
            userIntent: userIntent
        )

        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: messages,
            thinking: .enabled(effort: configuration.darkroomReasoningEffort),
            temperature: nil,
            maxTokens: 800,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.burstTimeout
        )
        let decoded: BurstSelectionResult = try decodeSanitizedJSON(
            BurstSelectionResult.self,
            from: rawContent
        )
        return decoded.validated(shotCount: images.count)
    }

    // MARK: - Protocol B-ContactSheet (V3.0): Master 3-Variant Contact Sheet (`一拍三境`)

    public func generateMasterContactSheet(
        imageData: Data,
        telemetry: CameraTelemetry = .neutral,
        masks: [String] = [],
        baseRecipe: ColorRecipe = .identity
    ) async throws -> MasterContactSheetResult {
        try checkCancellation()

        let encoded = try encodeImage(imageData, preset: .darkroom)
        let messages = PromptBuilder.buildContactSheetMessages(
            encodedImage: encoded,
            telemetry: telemetry,
            masks: masks,
            baseRecipe: baseRecipe
        )

        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: messages,
            thinking: .enabled(effort: configuration.darkroomReasoningEffort),
            temperature: nil,
            maxTokens: 2800,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.darkroomTimeout
        )
        let decoded: MasterContactSheetResult = try decodeSanitizedJSON(
            MasterContactSheetResult.self,
            from: rawContent
        )
        return normalizeMasterContactSheet(decoded, baseRecipe: baseRecipe)
    }

    // MARK: - Protocol D (V3.0): Look DNA Compiler (`偷光偷色`)

    public func extractFilmDNA(referenceImageData: Data) async throws -> FilmDNARecipe {
        try checkCancellation()

        let encoded = try encodeImage(referenceImageData, preset: .darkroom)
        let messages = PromptBuilder.buildFilmDNAMessages(encodedImage: encoded)

        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: messages,
            thinking: .enabled(effort: configuration.darkroomReasoningEffort),
            temperature: nil,
            maxTokens: 1600,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.darkroomTimeout
        )
        let decoded: FilmDNARecipe = try decodeSanitizedJSON(FilmDNARecipe.self, from: rawContent)
        return normalizeFilmDNA(decoded)
    }

    private func normalizeMasterContactSheet(
        _ raw: MasterContactSheetResult,
        baseRecipe: ColorRecipe
    ) -> MasterContactSheetResult {
        let clamped = raw.clamped()
        var cleanVariants: [MasterPrintVariant] = []
        var usedIDs: Set<String> = []

        for (index, variant) in clamped.variants.prefix(3).enumerated() {
            var recipe = variant.recipe.clamped()
            recipe.film.lutID = Self.sanitizeLUTID(recipe.film.lutID)
            if PromptBuilder.containsBannedJargon(recipe.styleName) {
                recipe.styleName = "大师成片 \(index + 1)"
            }
            if PromptBuilder.containsBannedJargon(recipe.explanation) {
                recipe.explanation = ""
            }

            var resolvedID = variant.id.trimmingCharacters(in: .whitespacesAndNewlines)
            if resolvedID.isEmpty || usedIDs.contains(resolvedID) {
                resolvedID = "variant_\(index + 1)"
            }
            usedIDs.insert(resolvedID)

            let cleanTitle: String
            if variant.title.isEmpty || PromptBuilder.containsBannedJargon(variant.title) {
                cleanTitle = ["境一 · 叙事胶片", "境二 · 银幕宽画", "境三 · 银盐黑白"][min(index, 2)]
            } else {
                cleanTitle = String(variant.title.prefix(14))
            }

            let cleanSubtitle: String
            if variant.subtitle.isEmpty || PromptBuilder.containsBannedJargon(variant.subtitle) {
                cleanSubtitle = ["自然耐看，留住此刻呼吸感", "宽画幅拉开故事光影张力", "抽离杂色，只剩纯粹明暗"][min(index, 2)]
            } else {
                cleanSubtitle = String(variant.subtitle.prefix(24))
            }

            let aspectBadge = (variant.aspectBadge.isEmpty || PromptBuilder.containsBannedJargon(variant.aspectBadge))
                ? (recipe.geometry.aspectRatio == .original ? "原画幅" : recipe.geometry.aspectRatio.rawValue)
                : String(variant.aspectBadge.prefix(10))

            cleanVariants.append(
                MasterPrintVariant(
                    id: resolvedID,
                    title: cleanTitle,
                    subtitle: cleanSubtitle,
                    aspectBadge: aspectBadge,
                    recipe: recipe
                ).clamped()
            )
        }

        // Guarantee exactly 3 distinct master variants so the Darkroom Lightbox never breaks.
        if cleanVariants.count < 3 {
            let existingLUTs = Set(cleanVariants.compactMap(\.recipe.film.lutID))
            let fallbacks = Self.defaultContactSheetFallbacks(baseRecipe: baseRecipe)
            var usedFallbackIDs: Set<String> = []
            for fallback in fallbacks where cleanVariants.count < 3 {
                if let lut = fallback.recipe.film.lutID, existingLUTs.contains(lut) {
                    continue
                }
                usedFallbackIDs.insert(fallback.id)
                var unique = fallback
                if usedIDs.contains(unique.id) {
                    unique.id = "fallback_\(cleanVariants.count + 1)"
                }
                usedIDs.insert(unique.id)
                cleanVariants.append(unique)
            }
            for fallback in fallbacks where cleanVariants.count < 3 && !usedFallbackIDs.contains(fallback.id) {
                usedFallbackIDs.insert(fallback.id)
                var unique = fallback
                var candidateID = "fallback_\(cleanVariants.count + 1)"
                while usedIDs.contains(candidateID) {
                    candidateID += "_alt"
                }
                unique.id = candidateID
                usedIDs.insert(unique.id)
                cleanVariants.append(unique)
            }
        }

        let cleanCuratorNote: String
        if clamped.curatorNote.isEmpty || PromptBuilder.containsBannedJargon(clamped.curatorNote) {
            cleanCuratorNote = "同一瞬间洗出三种大师胶片味道"
        } else {
            cleanCuratorNote = String(clamped.curatorNote.prefix(32))
        }

        return MasterContactSheetResult(
            variants: Array(cleanVariants.prefix(3)),
            curatorNote: cleanCuratorNote
        ).clamped()
    }

    private static func defaultContactSheetFallbacks(baseRecipe: ColorRecipe) -> [MasterPrintVariant] {
        let baseStraighten = baseRecipe.clamped().geometry.straightenDegrees
        return [
            MasterPrintVariant(
                id: "v1_narrative",
                title: "境一 · 纪实胶片",
                subtitle: "克制干净，留住日常里的电影呼吸感",
                aspectBadge: "3:2",
                recipe: ColorRecipe(
                    styleName: "纪实胶片",
                    explanation: "绿调克制，色彩柔和耐看",
                    global: GlobalAdjustments(exposure: 0.0, contrast: 1.03, highlights: -0.10, shadows: 0.12),
                    film: FilmAdjustments(grainAmount: 0.11, grainSize: 1.02, halationAmount: 0.06, vignetteIntensity: 0.10, lutID: "fuji_classic_chrome", lutIntensity: 0.90),
                    geometry: GeometryAdjustments(straightenDegrees: baseStraighten, aspectRatio: .ratio3x2, cropCenterOffset: .zero, cropScale: 0.96)
                ).clamped()
            ),
            MasterPrintVariant(
                id: "v2_cinema",
                title: "境二 · 银幕宽画",
                subtitle: "宽银幕裁切，青橙光影拉开故事张力",
                aspectBadge: "2.39:1",
                recipe: ColorRecipe(
                    styleName: "银幕宽画",
                    explanation: "冷暖碰撞搭配柔光晕，氛围拉满",
                    global: GlobalAdjustments(exposure: -0.08, contrast: 1.05, highlights: -0.16, shadows: 0.08, temperatureDelta: -90),
                    film: FilmAdjustments(grainAmount: 0.15, grainSize: 1.08, halationAmount: 0.24, vignetteIntensity: 0.16, lutID: "cinestill_800t", lutIntensity: 0.92),
                    geometry: GeometryAdjustments(straightenDegrees: baseStraighten, aspectRatio: .ratio239x100, cropCenterOffset: .zero, cropScale: 0.90)
                ).clamped()
            ),
            MasterPrintVariant(
                id: "v3_gallery",
                title: "境三 · 银盐黑白",
                subtitle: "抽离杂色，只剩纯粹明暗与细腻颗粒",
                aspectBadge: "4:5",
                recipe: ColorRecipe(
                    styleName: "银盐黑白",
                    explanation: "经典黑白层次，隽永高级",
                    global: GlobalAdjustments(exposure: 0.02, contrast: 1.08, highlights: -0.08, shadows: 0.06),
                    film: FilmAdjustments(grainAmount: 0.18, grainSize: 1.05, halationAmount: 0.0, vignetteIntensity: 0.16, lutID: "leica_monochrom", lutIntensity: 1.0),
                    geometry: GeometryAdjustments(straightenDegrees: baseStraighten, aspectRatio: .ratio4x5, cropCenterOffset: .zero, cropScale: 0.88)
                ).clamped()
            )
        ]
    }

    private func normalizeFilmDNA(_ raw: FilmDNARecipe) -> FilmDNARecipe {
        var dna = raw.clamped()
        // Always mint a fresh UUID so repeated/similar AI extractions never collide on `id`
        // or overwrite another saved Film DNA stock in `FilmLUTEngine`'s global 3D LUT cache.
        let freshID = UUID().uuidString
        dna.id = freshID
        dna.lutID = "dna_\(freshID)"
        let trimmedName = dna.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty || PromptBuilder.containsBannedJargon(trimmedName) {
            dna.name = "私人电影卷"
        } else {
            dna.name = String(trimmedName.prefix(12))
        }

        let trimmedNote = dna.usageNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedNote.isEmpty || PromptBuilder.containsBannedJargon(trimmedNote) {
            dna.usageNote = "适合日常光影与人像"
        } else {
            dna.usageNote = String(trimmedNote.prefix(20))
        }
        return dna.clamped()
    }
}
