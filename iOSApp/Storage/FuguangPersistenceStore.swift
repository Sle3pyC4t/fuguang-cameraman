import Combine
import Foundation
import FuguangCore
import SwiftData

// MARK: - FuguangPersistenceStore

/// `@MainActor` observable repository bridging SwiftData entities to Sendable `FuguangCore` DTOs
/// for clean SwiftUI consumption across Viewfinder, Darkroom, and Preset Library screens.
@MainActor
public final class FuguangPersistenceStore: ObservableObject {

    @Published public private(set) var presets: [UserPresetDTO] = UserPresetDTO.builtInPresets
    @Published public private(set) var pinnedPresets: [UserPresetDTO] = UserPresetDTO.builtInPresets
    @Published public private(set) var projects: [PhotoProjectDTO] = []
    @Published public private(set) var isReady: Bool = false
    /// Diagnostic flag set to `true` when persistent SQLite storage failed and the store fell back
    /// cleanly to an in-memory container (or transient DTO storage) without crashing.
    @Published public private(set) var isUsingInMemoryFallback: Bool = false

    public private(set) var container: ModelContainer?

    // Queued mutations submitted during cold start before SQLite finishes booting.
    private var pendingEarlyPresetUpserts: [UUID: UserPresetDTO] = [:]
    private var pendingEarlyPresetDeletes: Set<UUID> = []
    private var pendingEarlyProjectUpserts: [UUID: PhotoProjectDTO] = [:]
    private var pendingEarlyProjectDeletes: Set<UUID> = []

    public init(container: ModelContainer? = nil) {
        self.container = container
        if container != nil {
            self.isReady = true
            reloadAll()
        }
    }

    /// Asynchronously attaches the persistent SwiftData container without blocking cold-start camera preview,
    /// and flushes any early in-memory saves made before storage finished initializing.
    public func initializeAsync(inMemory: Bool = false) async {
        guard container == nil else {
            reloadAll()
            return
        }
        let result = await FuguangModelContainer.makeContainerAsync(inMemory: inMemory)
        isUsingInMemoryFallback = result.usedInMemoryFallback
        container = result.container
        isReady = true
        if let created = result.container {
            flushPendingEarlyMutations(into: created)
            reloadAll()
        }
    }

    /// Reloads all presets and photo projects from SwiftData into published DTO snapshots
    /// using deterministic sort descriptors (`createdAt` + `id` tie-breaker).
    public func reloadAll() {
        guard let container = container else { return }
        let context = container.mainContext

        let presetDescriptor = FetchDescriptor<UserPresetEntity>(
            sortBy: [
                SortDescriptor(\UserPresetEntity.createdAt, order: .forward),
                SortDescriptor(\UserPresetEntity.id, order: .forward)
            ]
        )
        if let entities = try? context.fetch(presetDescriptor) {
            let dtos = entities.map { $0.toDTO() }
            presets = dtos.isEmpty ? UserPresetDTO.builtInPresets : dtos
            let pinned = presets.filter(\.isPinnedToViewfinder)
            pinnedPresets = pinned.isEmpty ? [UserPresetDTO.builtInPresets[0]] : pinned
            rehydrateFilmDNALUTs()
        }

        let projectDescriptor = FetchDescriptor<PhotoProjectEntity>(
            sortBy: [
                SortDescriptor(\PhotoProjectEntity.updatedAt, order: .reverse),
                SortDescriptor(\PhotoProjectEntity.id, order: .forward)
            ]
        )
        if let projectEntities = try? context.fetch(projectDescriptor) {
            projects = projectEntities.map { $0.toDTO() }
        }
    }

    // MARK: - Film DNA Rehydration & 1-Tap Save

    /// Compiles and registers any persisted Look DNA 3D LUTs not yet active in `FilmLUTEngine`
    /// asynchronously off `@MainActor` (`< 9ms` each) so custom film rolls render at 60fps from cold start.
    public func rehydrateFilmDNALUTs() {
        let pendingDNA: [FilmDNARecipe] = presets.compactMap { preset in
            guard let dna = preset.filmDNA else { return nil }
            return FilmLUTEngine.isLUTRegistered(id: dna.lutID) ? nil : dna
        }
        guard !pendingDNA.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            for dna in pendingDNA {
                if !FilmLUTEngine.isLUTRegistered(id: dna.lutID) {
                    _ = FilmLUTEngine.compileAndRegisterFilmDNA(dna)
                }
            }
        }
    }

    /// Compiles and registers a `FilmDNARecipe` into `FilmLUTEngine`, persists it as a `UserPresetDTO`
    /// in SwiftData with collision-free `lutID` protection, and returns the saved DTO ready for 60fps viewfinder use.
    @discardableResult
    public func saveFilmDNAPreset(
        _ dna: FilmDNARecipe,
        thumbnailData: Data? = nil,
        pinnedToViewfinder: Bool = true
    ) -> UserPresetDTO {
        var sanitized = dna.clamped()
        let parsedID = UUID(uuidString: sanitized.id)
        let collidesWithOtherPreset = presets.contains { existing in
            let existingLUT = existing.filmDNA?.lutID ?? existing.recipe.film.lutID
            return existingLUT == sanitized.lutID && existing.id != parsedID
        }
        let presetID: UUID
        if let parsedID = parsedID, !collidesWithOtherPreset {
            presetID = parsedID
        } else {
            let freshID = UUID()
            presetID = freshID
            sanitized.id = freshID.uuidString
            sanitized.lutID = "dna_\(freshID.uuidString)"
        }
        // Unconditionally compile & register so the saved stock's 33^3 LUT is guaranteed fresh in cache.
        _ = FilmLUTEngine.compileAndRegisterFilmDNA(sanitized)

        let now = Date()
        let dto = UserPresetDTO(
            id: presetID,
            name: sanitized.name,
            recipe: sanitized.toColorRecipe(),
            thumbnailData: thumbnailData,
            isPinnedToViewfinder: pinnedToViewfinder,
            createdAt: now,
            updatedAt: now,
            filmDNA: sanitized
        )
        savePreset(dto)
        return dto
    }

    // MARK: - Preset CRUD

    /// Inserts or updates a `UserPresetDTO` in SwiftData (or queues if store is still booting).
    public func savePreset(_ dto: UserPresetDTO) {
        guard let container = container else {
            pendingEarlyPresetDeletes.remove(dto.id)
            pendingEarlyPresetUpserts[dto.id] = dto
            upsertInMemoryPreset(dto)
            return
        }
        upsertPreset(dto, in: container.mainContext)
        try? container.mainContext.save()
        reloadAll()
    }

    /// Toggles `isPinnedToViewfinder` for a saved preset.
    public func togglePinPreset(id: UUID) {
        guard var preset = presets.first(where: { $0.id == id }) else { return }
        preset.isPinnedToViewfinder.toggle()
        preset.updatedAt = Date()
        savePreset(preset)
    }

    /// Deletes a saved preset by ID (protects the built-in `"原图"` identity preset from accidental deletion).
    public func deletePreset(id: UUID) {
        guard id != UserPresetDTO.originalPresetID else { return }
        guard let container = container else {
            pendingEarlyPresetUpserts.removeValue(forKey: id)
            pendingEarlyPresetDeletes.insert(id)
            presets.removeAll { $0.id == id }
            let pinned = presets.filter(\.isPinnedToViewfinder)
            pinnedPresets = pinned.isEmpty ? [UserPresetDTO.builtInPresets[0]] : pinned
            return
        }
        deletePreset(id: id, in: container.mainContext)
        try? container.mainContext.save()
        reloadAll()
    }

    // MARK: - PhotoProject CRUD

    /// Inserts or updates a `PhotoProjectDTO` in SwiftData (or queues if store is still booting).
    public func saveProject(_ dto: PhotoProjectDTO) {
        guard let container = container else {
            pendingEarlyProjectDeletes.remove(dto.id)
            pendingEarlyProjectUpserts[dto.id] = dto
            if let idx = projects.firstIndex(where: { $0.id == dto.id }) {
                projects[idx] = dto
            } else {
                projects.insert(dto, at: 0)
            }
            return
        }
        upsertProject(dto, in: container.mainContext)
        try? container.mainContext.save()
        reloadAll()
    }

    /// Looks up an existing Darkroom project by its PhotoKit `PHAsset.localIdentifier`.
    public func fetchProject(phAssetLocalID: String) -> PhotoProjectDTO? {
        if let cached = projects.first(where: { $0.phAssetLocalID == phAssetLocalID }) {
            return cached
        }
        guard let container = container else { return nil }
        let context = container.mainContext
        let descriptor = FetchDescriptor<PhotoProjectEntity>(
            predicate: #Predicate<PhotoProjectEntity> { $0.phAssetLocalID == phAssetLocalID }
        )
        return (try? context.fetch(descriptor).first)?.toDTO()
    }

    /// Deletes a `PhotoProjectEntity` by ID.
    public func deleteProject(id: UUID) {
        guard let container = container else {
            pendingEarlyProjectUpserts.removeValue(forKey: id)
            pendingEarlyProjectDeletes.insert(id)
            projects.removeAll { $0.id == id }
            return
        }
        deleteProject(id: id, in: container.mainContext)
        try? container.mainContext.save()
        reloadAll()
    }

    // MARK: - Internal Persistence Helpers

    private func flushPendingEarlyMutations(into container: ModelContainer) {
        guard !pendingEarlyPresetUpserts.isEmpty
            || !pendingEarlyPresetDeletes.isEmpty
            || !pendingEarlyProjectUpserts.isEmpty
            || !pendingEarlyProjectDeletes.isEmpty else {
            return
        }

        let context = container.mainContext
        for id in pendingEarlyPresetDeletes {
            deletePreset(id: id, in: context)
        }
        for dto in pendingEarlyPresetUpserts.values {
            upsertPreset(dto, in: context)
        }
        for id in pendingEarlyProjectDeletes {
            deleteProject(id: id, in: context)
        }
        for dto in pendingEarlyProjectUpserts.values {
            upsertProject(dto, in: context)
        }
        try? context.save()

        pendingEarlyPresetUpserts.removeAll()
        pendingEarlyPresetDeletes.removeAll()
        pendingEarlyProjectUpserts.removeAll()
        pendingEarlyProjectDeletes.removeAll()
    }

    private func upsertPreset(_ dto: UserPresetDTO, in context: ModelContext) {
        let targetID = dto.id
        let descriptor = FetchDescriptor<UserPresetEntity>(
            predicate: #Predicate<UserPresetEntity> { $0.id == targetID }
        )
        if let existing = try? context.fetch(descriptor).first {
            existing.apply(dto: dto)
        } else {
            context.insert(UserPresetEntity.fromDTO(dto))
        }
    }

    private func deletePreset(id: UUID, in context: ModelContext) {
        let targetID = id
        let descriptor = FetchDescriptor<UserPresetEntity>(
            predicate: #Predicate<UserPresetEntity> { $0.id == targetID }
        )
        if let existing = try? context.fetch(descriptor).first {
            context.delete(existing)
        }
    }

    private func upsertProject(_ dto: PhotoProjectDTO, in context: ModelContext) {
        let targetID = dto.id
        let descriptor = FetchDescriptor<PhotoProjectEntity>(
            predicate: #Predicate<PhotoProjectEntity> { $0.id == targetID }
        )
        if let existing = try? context.fetch(descriptor).first {
            existing.apply(dto: dto)
        } else {
            context.insert(PhotoProjectEntity.fromDTO(dto))
        }
    }

    private func deleteProject(id: UUID, in context: ModelContext) {
        let targetID = id
        let descriptor = FetchDescriptor<PhotoProjectEntity>(
            predicate: #Predicate<PhotoProjectEntity> { $0.id == targetID }
        )
        if let existing = try? context.fetch(descriptor).first {
            context.delete(existing)
        }
    }

    private func upsertInMemoryPreset(_ dto: UserPresetDTO) {
        if let idx = presets.firstIndex(where: { $0.id == dto.id }) {
            presets[idx] = dto
        } else {
            presets.append(dto)
        }
        let pinned = presets.filter(\.isPinnedToViewfinder)
        pinnedPresets = pinned.isEmpty ? [UserPresetDTO.builtInPresets[0]] : pinned
    }
}
