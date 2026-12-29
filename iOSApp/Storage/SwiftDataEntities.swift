import Foundation
import FuguangCore
import os
import SwiftData

// MARK: - Shared JSON Codec Helpers

private enum FuguangEntityCodec {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder = JSONDecoder()

    static func encode<T: Encodable>(_ value: T) -> Data {
        (try? encoder.encode(value)) ?? Data()
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        guard !data.isEmpty else { return nil }
        return try? decoder.decode(type, from: data)
    }
}

// MARK: - PhotoProjectEntity

/// SwiftData persistent entity backing a non-destructive AI Darkroom editing project.
/// Bridges 1:1 with `FuguangCore.PhotoProjectDTO`.
@Model
public final class PhotoProjectEntity {
    @Attribute(.unique) public var id: UUID
    public var phAssetLocalID: String
    public var createdAt: Date
    public var updatedAt: Date
    public var telemetryJSON: Data?
    public var currentRecipeJSON: Data
    public var recipeHistoryJSON: Data
    public var chatHistoryJSON: Data

    public init(
        id: UUID = UUID(),
        phAssetLocalID: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        telemetryJSON: Data? = nil,
        currentRecipeJSON: Data = Data(),
        recipeHistoryJSON: Data = Data(),
        chatHistoryJSON: Data = Data()
    ) {
        self.id = id
        self.phAssetLocalID = phAssetLocalID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.telemetryJSON = telemetryJSON
        self.currentRecipeJSON = currentRecipeJSON.isEmpty
            ? FuguangEntityCodec.encode(ColorRecipe.identity)
            : currentRecipeJSON
        self.recipeHistoryJSON = recipeHistoryJSON.isEmpty
            ? FuguangEntityCodec.encode([ColorRecipe]())
            : recipeHistoryJSON
        self.chatHistoryJSON = chatHistoryJSON.isEmpty
            ? FuguangEntityCodec.encode([ChatTurnDTO]())
            : chatHistoryJSON
    }

    // MARK: - Typed Accessors

    public var telemetry: CameraTelemetry? {
        get {
            telemetryJSON.flatMap { FuguangEntityCodec.decode(CameraTelemetry.self, from: $0) }
        }
        set {
            telemetryJSON = newValue.map { FuguangEntityCodec.encode($0) }
        }
    }

    public var currentRecipe: ColorRecipe {
        get {
            FuguangEntityCodec.decode(ColorRecipe.self, from: currentRecipeJSON)?.clamped() ?? .identity
        }
        set {
            currentRecipeJSON = FuguangEntityCodec.encode(newValue.clamped())
        }
    }

    public var recipeHistory: [ColorRecipe] {
        get {
            FuguangEntityCodec.decode([ColorRecipe].self, from: recipeHistoryJSON) ?? []
        }
        set {
            recipeHistoryJSON = FuguangEntityCodec.encode(newValue.map { $0.clamped() })
        }
    }

    public var chatHistory: [ChatTurnDTO] {
        get {
            FuguangEntityCodec.decode([ChatTurnDTO].self, from: chatHistoryJSON) ?? []
        }
        set {
            chatHistoryJSON = FuguangEntityCodec.encode(newValue)
        }
    }

    // MARK: - DTO Bridging

    public static func fromDTO(_ dto: PhotoProjectDTO) -> PhotoProjectEntity {
        PhotoProjectEntity(
            id: dto.id,
            phAssetLocalID: dto.phAssetLocalID,
            createdAt: dto.createdAt,
            updatedAt: dto.updatedAt,
            telemetryJSON: dto.telemetry.map { FuguangEntityCodec.encode($0) },
            currentRecipeJSON: FuguangEntityCodec.encode(dto.currentRecipe.clamped()),
            recipeHistoryJSON: FuguangEntityCodec.encode(dto.recipeHistory.map { $0.clamped() }),
            chatHistoryJSON: FuguangEntityCodec.encode(dto.chatHistory)
        )
    }

    public func apply(dto: PhotoProjectDTO) {
        phAssetLocalID = dto.phAssetLocalID
        updatedAt = dto.updatedAt
        telemetry = dto.telemetry
        currentRecipe = dto.currentRecipe
        recipeHistory = dto.recipeHistory
        chatHistory = dto.chatHistory
    }

    public func toDTO() -> PhotoProjectDTO {
        PhotoProjectDTO(
            id: id,
            phAssetLocalID: phAssetLocalID,
            createdAt: createdAt,
            updatedAt: updatedAt,
            telemetry: telemetry,
            currentRecipe: currentRecipe,
            recipeHistory: recipeHistory,
            chatHistory: chatHistory
        )
    }
}

// MARK: - UserPresetEntity

/// SwiftData persistent entity backing a saved film look / AI color recipe preset.
/// Bridges 1:1 with `FuguangCore.UserPresetDTO`.
@Model
public final class UserPresetEntity {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var recipeJSON: Data
    @Attribute(.externalStorage) public var thumbnailData: Data?
    public var isPinnedToViewfinder: Bool
    public var createdAt: Date
    public var updatedAt: Date
    /// Optional V3.0 Look DNA recipe JSON (`FilmDNARecipe`) — lightweight optional column for seamless SwiftData migration.
    public var filmDNAJSON: Data?

    public init(
        id: UUID = UUID(),
        name: String,
        recipeJSON: Data = Data(),
        thumbnailData: Data? = nil,
        isPinnedToViewfinder: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        filmDNAJSON: Data? = nil
    ) {
        self.id = id
        self.name = name
        self.recipeJSON = recipeJSON.isEmpty
            ? FuguangEntityCodec.encode(ColorRecipe.identity)
            : recipeJSON
        self.thumbnailData = thumbnailData
        self.isPinnedToViewfinder = isPinnedToViewfinder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.filmDNAJSON = filmDNAJSON
    }

    // MARK: - Typed Accessors

    public var recipe: ColorRecipe {
        get {
            FuguangEntityCodec.decode(ColorRecipe.self, from: recipeJSON)?.clamped() ?? .identity
        }
        set {
            recipeJSON = FuguangEntityCodec.encode(newValue.clamped())
        }
    }

    public var filmDNA: FilmDNARecipe? {
        get {
            filmDNAJSON.flatMap { FuguangEntityCodec.decode(FilmDNARecipe.self, from: $0)?.clamped() }
        }
        set {
            filmDNAJSON = newValue.map { FuguangEntityCodec.encode($0.clamped()) }
        }
    }

    // MARK: - DTO Bridging

    public static func fromDTO(_ dto: UserPresetDTO) -> UserPresetEntity {
        UserPresetEntity(
            id: dto.id,
            name: dto.name,
            recipeJSON: FuguangEntityCodec.encode(dto.recipe.clamped()),
            thumbnailData: dto.thumbnailData,
            isPinnedToViewfinder: dto.isPinnedToViewfinder,
            createdAt: dto.createdAt,
            updatedAt: dto.updatedAt,
            filmDNAJSON: dto.filmDNA.map { FuguangEntityCodec.encode($0.clamped()) }
        )
    }

    public func apply(dto: UserPresetDTO) {
        name = dto.name
        recipe = dto.recipe
        thumbnailData = dto.thumbnailData
        isPinnedToViewfinder = dto.isPinnedToViewfinder
        updatedAt = dto.updatedAt
        filmDNA = dto.filmDNA
    }

    public func toDTO() -> UserPresetDTO {
        UserPresetDTO(
            id: id,
            name: name,
            recipe: recipe,
            thumbnailData: thumbnailData,
            isPinnedToViewfinder: isPinnedToViewfinder,
            createdAt: createdAt,
            updatedAt: updatedAt,
            filmDNA: filmDNA
        )
    }
}

// MARK: - FuguangModelContainer

/// Factory and asynchronous initializer for the 扶光 SwiftData stack.
///
/// Supports off-main-thread initialization (`makeContainerAsync`) so app cold start opens directly
/// into the live viewfinder in `< 0.5s` without waiting on SQLite store setup, and falls back cleanly
/// to in-memory storage instead of crashing if persistent storage cannot be opened.
public enum FuguangModelContainer {

    private static var logger: Logger {
        Logger(subsystem: "com.fuguang.cameraman", category: "storage")
    }

    public static var schema: Schema {
        Schema([
            PhotoProjectEntity.self,
            UserPresetEntity.self
        ])
    }

    /// Creates a `ModelContainer` synchronously (use `makeContainerAsync` on app launch for non-blocking cold start).
    /// Explicitly disables App Group and CloudKit containers so free Apple ID / Sideloadly builds never probe
    /// paid entitlements.
    public static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let configuration = ModelConfiguration(
            "FuguangStore",
            schema: schema,
            isStoredInMemoryOnly: inMemory,
            allowsSave: true,
            groupContainer: .none,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    /// Creates a resilient `ModelContainer`, gracefully falling back to an anonymous in-memory store
    /// (and logging via `os.Logger`) if persistent SQLite storage fails — never traps with `fatalError`.
    public static func makeResilientContainer(
        inMemory: Bool = false
    ) -> (container: ModelContainer?, usedInMemoryFallback: Bool) {
        if !inMemory {
            do {
                let persistent = try makeContainer(inMemory: false)
                return (persistent, false)
            } catch {
                logger.error("Persistent SwiftData store failed (\(error.localizedDescription, privacy: .public)); falling back to in-memory store.")
            }
        }

        do {
            let fallbackConfig = ModelConfiguration(
                schema: schema,
                isStoredInMemoryOnly: true
            )
            let fallback = try ModelContainer(for: schema, configurations: [fallbackConfig])
            return (fallback, !inMemory)
        } catch {
            logger.fault("In-memory SwiftData fallback failed (\(error.localizedDescription, privacy: .public)); continuing with transient DTO storage.")
            return (nil, true)
        }
    }

    /// Initializes the SwiftData `ModelContainer`, seeds starter built-in presets, and pre-compiles
    /// all persisted Look DNA 3D LUTs off the main thread so frame 0 renders custom film rolls immediately.
    public static func makeContainerAsync(
        inMemory: Bool = false
    ) async -> (container: ModelContainer?, usedInMemoryFallback: Bool) {
        await Task.detached(priority: .utility) {
            let result = makeResilientContainer(inMemory: inMemory)
            if let container = result.container {
                seedBuiltInPresetsIfNeeded(
                    in: container,
                    inMemory: inMemory || result.usedInMemoryFallback
                )
                rehydratePersistedFilmDNALUTs(in: container)
            }
            return result
        }.value
    }

    /// Compiles and registers every persisted `FilmDNARecipe` 3D LUT in `FilmLUTEngine` off the main thread.
    public static func rehydratePersistedFilmDNALUTs(in container: ModelContainer) {
        let context = ModelContext(container)
        let entities: [UserPresetEntity] = (try? context.fetch(FetchDescriptor<UserPresetEntity>())) ?? []
        for entity in entities {
            guard let dna = entity.filmDNA else { continue }
            if !FilmLUTEngine.isLUTRegistered(id: dna.lutID) {
                _ = FilmLUTEngine.compileAndRegisterFilmDNA(dna)
            }
        }
    }

    private static let builtInSchemaVersionKey = "fuguang.presets.builtinSchemaVersion"
    private static let currentBuiltInSchemaVersion = 3
    private static let legacyBuiltInNames: Set<String> = [
        // Legacy V1 names
        "富士 Classic Chrome",
        "日落暖金胶片",
        "雨夜青橙电影",
        // Legacy V2 (pre-3D-LUT) names
        "清透人像",
        "美食增香",
        "温柔日落",
        "复古胶片",
        "高级黑白"
    ]

    /// Seeds `UserPresetDTO.builtInPresets` on first launch and seamlessly migrates legacy V1/V2
    /// built-in presets to the 6 Pro 3D LUT film presets (`原图`, `富士经典`, `柯达暖调`,
    /// `理光街头`, `港风青橙`, `徕卡黑白`) while strictly preserving all user-created custom presets.
    public static func seedBuiltInPresetsIfNeeded(
        in container: ModelContainer,
        inMemory: Bool = false
    ) {
        let context = ModelContext(container)
        let existing: [UserPresetEntity] = (try? context.fetch(FetchDescriptor<UserPresetEntity>())) ?? []
        var existingByID: [UUID: UserPresetEntity] = [:]
        existingByID.reserveCapacity(existing.count)
        for entity in existing {
            existingByID[entity.id] = entity
        }

        let defaults = UserDefaults.standard
        let storedVersion = defaults.integer(forKey: builtInSchemaVersionKey)
        let builtInIDs = Set(UserPresetDTO.builtInPresets.map(\.id))
        let hasLegacyBuiltIn = existing.contains {
            builtInIDs.contains($0.id) && legacyBuiltInNames.contains($0.name)
        }
        let needsFullReconcile = existing.isEmpty || storedVersion < currentBuiltInSchemaVersion || hasLegacyBuiltIn

        var didMutate = false

        if needsFullReconcile {
            for builtIn in UserPresetDTO.builtInPresets {
                if let entity = existingByID[builtIn.id] {
                    entity.name = builtIn.name
                    entity.recipe = builtIn.recipe
                    // Clear stale V1/V2 cached thumbnails so PresetLibraryView renders fresh 3D LUT previews.
                    entity.thumbnailData = nil
                    entity.isPinnedToViewfinder = builtIn.isPinnedToViewfinder
                    entity.createdAt = builtIn.createdAt
                    entity.updatedAt = builtIn.updatedAt
                    didMutate = true
                } else {
                    context.insert(UserPresetEntity.fromDTO(builtIn))
                    didMutate = true
                }
            }
        } else if existingByID[UserPresetDTO.originalPresetID] == nil,
                  let originalPreset = UserPresetDTO.builtInPresets.first(where: { $0.id == UserPresetDTO.originalPresetID }) {
            // Always guarantee the pinned "原图" passthrough preset exists.
            context.insert(UserPresetEntity.fromDTO(originalPreset))
            didMutate = true
        }

        if didMutate {
            do {
                try context.save()
                // Only advance schema version AFTER persistent SQLite save succeeds.
                if needsFullReconcile && !inMemory {
                    defaults.set(currentBuiltInSchemaVersion, forKey: builtInSchemaVersionKey)
                }
            } catch {
                // Leave schema version untouched so migration retries cleanly on next launch.
            }
        } else if needsFullReconcile && !inMemory {
            defaults.set(currentBuiltInSchemaVersion, forKey: builtInSchemaVersionKey)
        }
    }
}
