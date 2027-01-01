import Combine
import Foundation
import FuguangCore

/// AI Guidance operating mode in the live viewfinder.
public enum DirectorOperatingMode: String, CaseIterable, Identifiable, Sendable {
    case manual = "manual"
    case autoPatrol = "autoPatrol"
    case off = "off"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .manual: return "点按"
        case .autoPatrol: return "自动"
        case .off: return "关"
        }
    }

    public var displayName: String {
        switch self {
        case .manual: return "点按引导"
        case .autoPatrol: return "自动引导"
        case .off: return "关闭引导"
        }
    }

    public var systemImage: String {
        switch self {
        case .manual: return "sparkles"
        case .autoPatrol: return "dot.radiowaves.left.and.right"
        case .off: return "sparkles.slash"
        }
    }

    public var next: DirectorOperatingMode {
        switch self {
        case .manual: return .autoPatrol
        case .autoPatrol: return .off
        case .off: return .manual
        }
    }
}

/// Centralized application settings backed by Keychain (`SecretStoreProtocol`) for the DeepSeek API Key
/// and `UserDefaults` for endpoint, model, guidance cadence, Pro mode, RAW preference, and haptics.
///
/// Cold-start safe: reads `UserDefaults` synchronously and loads the Keychain secret asynchronously
/// so `AVCaptureSession` startup is never blocked by Keychain IPC.
@MainActor
public final class AppSettings: ObservableObject {

    // MARK: - UserDefaults Keys

    private enum DefaultsKey {
        static let baseURL = "com.fuguang.cameraman.settings.baseURL"
        static let modelName = "com.fuguang.cameraman.settings.modelName"
        static let directorMode = "com.fuguang.cameraman.settings.directorMode"
        static let autoPatrolInterval = "com.fuguang.cameraman.settings.autoPatrolInterval"
        static let darkroomThinkingEnabled = "com.fuguang.cameraman.settings.darkroomThinkingEnabled"
        static let darkroomReasoningEffort = "com.fuguang.cameraman.settings.darkroomReasoningEffort"
        static let preferProRAW = "com.fuguang.cameraman.settings.preferProRAW"
        static let isProMode = "com.fuguang.cameraman.settings.isProMode"
        static let hapticsEnabled = "com.fuguang.cameraman.settings.hapticsEnabled"
        static let showGridOverlay = "com.fuguang.cameraman.settings.showGridOverlay"
        static let mirrorFrontCameraPhotosV2 = "com.fuguang.cameraman.settings.mirrorFrontCameraPhotosV2"
        static let agentBrainProvider = "com.fuguang.cameraman.settings.agentBrainProvider"
        static let qwenWorkspaceID = "com.fuguang.cameraman.settings.qwenWorkspaceID"
        static let qwenRegion = "com.fuguang.cameraman.settings.qwenRegion"
        static let qwenCustomWSSURL = "com.fuguang.cameraman.settings.qwenCustomWSSURL"
        static let qwenVoice = "com.fuguang.cameraman.settings.qwenVoice"
    }

    // MARK: - Dependencies

    public let secretStore: any SecretStoreProtocol
    private let defaults: UserDefaults
    private var isBootstrapping = false

    // MARK: - Published State

    /// DeepSeek API Key cached in memory after async Keychain hydration.
    @Published public private(set) var apiKey: String = ""

    /// Alibaba Cloud Bailian DashScope API Key cached in memory after async Keychain hydration.
    @Published public private(set) var qwenAPIKey: String = ""

    /// Whether Keychain hydration has completed.
    @Published public private(set) var hasLoadedAPIKey: Bool = false

    /// Active AI Cameraman brain backend (defaults to Qwen-Omni full-duplex realtime).
    @Published public var agentBrainProvider: AgentBrainProvider {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(agentBrainProvider.rawValue, forKey: DefaultsKey.agentBrainProvider)
        }
    }

    /// Alibaba Cloud Bailian dedicated Workspace ID (e.g. `llm-xxxxxxxx`).
    @Published public var qwenWorkspaceID: String {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(qwenWorkspaceID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: DefaultsKey.qwenWorkspaceID)
        }
    }

    /// Bailian regional WebSocket endpoint (`.beijing`, `.singapore`, or `.custom`).
    @Published public var qwenRegion: QwenRegion {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(qwenRegion.rawValue, forKey: DefaultsKey.qwenRegion)
        }
    }

    /// Custom encrypted `wss://` endpoint used when `qwenRegion == .custom`.
    @Published public var qwenCustomWSSURL: String {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(qwenCustomWSSURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: DefaultsKey.qwenCustomWSSURL)
        }
    }

    /// Bailian `qwen3-tts-flash` speaker voice ID (defaults to `Cherry`; legacy IDs auto-migrate cleanly).
    @Published public var qwenVoice: String {
        didSet {
            guard !isBootstrapping else { return }
            let normalized = QwenRealtimeConfiguration.normalizedTTSVoice(qwenVoice)
            if normalized != qwenVoice {
                qwenVoice = normalized
                return
            }
            defaults.set(normalized, forKey: DefaultsKey.qwenVoice)
        }
    }

    /// Last Keychain persistence error, if any.
    @Published public var lastKeychainError: String?

    /// Custom API Base URL (defaults to `https://api.deepseek.com`).
    @Published public var baseURLString: String {
        didSet {
            guard !isBootstrapping else { return }
            let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(trimmed.isEmpty ? DeepSeekConfiguration.defaultBaseURL.absoluteString : trimmed, forKey: DefaultsKey.baseURL)
        }
    }

    /// DeepSeek model identifier (defaults to `deepseek-flash`).
    @Published public var modelName: String {
        didSet {
            guard !isBootstrapping else { return }
            let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(trimmed.isEmpty ? DeepSeekConfiguration.defaultModel : trimmed, forKey: DefaultsKey.modelName)
        }
    }

    /// Current AI guidance mode (`manual` / `autoPatrol` / `off`).
    @Published public var directorMode: DirectorOperatingMode {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(directorMode.rawValue, forKey: DefaultsKey.directorMode)
        }
    }

    /// Convenience 2-state toggle backing the top-left `✨ 自动引导` pill:
    /// `true` = continuous auto guidance (`.autoPatrol`), `false` = on-demand via `✨ 帮我拍` (`.manual`).
    public var isAutoGuidanceEnabled: Bool {
        get { directorMode == .autoPatrol }
        set { directorMode = newValue ? .autoPatrol : .manual }
    }

    /// Interval in seconds between automatic viewfinder guidance checks (default `2.5s`).
    @Published public var autoPatrolInterval: Double {
        didSet {
            guard !isBootstrapping else { return }
            let clamped = min(max(autoPatrolInterval, 1.5), 10.0)
            if clamped != autoPatrolInterval {
                autoPatrolInterval = clamped
                return
            }
            defaults.set(clamped, forKey: DefaultsKey.autoPatrolInterval)
        }
    }

    /// Enables DeepSeek reasoning (`thinking: enabled`) in Darkroom post-capture grading & refinement.
    /// Live viewfinder Director ALWAYS disables thinking regardless of this flag for sub-second latency.
    @Published public var enableDarkroomThinking: Bool {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(enableDarkroomThinking, forKey: DefaultsKey.darkroomThinkingEnabled)
        }
    }

    /// Reasoning effort used when `enableDarkroomThinking` is active.
    @Published public var darkroomReasoningEffort: DeepSeekThinkingConfig.ReasoningEffort {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(darkroomReasoningEffort.rawValue, forKey: DefaultsKey.darkroomReasoningEffort)
        }
    }

    /// User preference for Apple ProRAW (iPhone 18 Pro) / Bayer RAW (iPhone 16) capture.
    /// Defaults to `false` so everyday shooting uses compact, high-quality HEIF without filling storage.
    @Published public var preferProRAW: Bool {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(preferProRAW, forKey: DefaultsKey.preferProRAW)
        }
    }

    /// Reveals optional manual hardware controls (physical aperture picker, RAW toggle, full 26-slider drawer).
    /// Defaults to `false` ("Look Pro, Operate Like a Fool" — Cinema Autopilot handles hardware silently).
    @Published public var isProMode: Bool {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(isProMode, forKey: DefaultsKey.isProMode)
        }
    }

    /// Enables crisp haptic feedback when alignment locks into the sweet spot and on shutter detents.
    @Published public var enableHaptics: Bool {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(enableHaptics, forKey: DefaultsKey.hapticsEnabled)
        }
    }

    /// Enables subtle rule-of-thirds composition grid lines in the viewfinder (default `false` for clean frame).
    @Published public var showGridOverlay: Bool {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(showGridOverlay, forKey: DefaultsKey.showGridOverlay)
        }
    }

    /// Mirrors saved front-camera selfie photos (defaults to `false` via V2 key so text is never backwards).
    @Published public var mirrorFrontCameraPhotos: Bool {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(mirrorFrontCameraPhotos, forKey: DefaultsKey.mirrorFrontCameraPhotosV2)
        }
    }

    // MARK: - Initialization

    public init(
        secretStore: any SecretStoreProtocol = KeychainStore(),
        defaults: UserDefaults = .standard
    ) {
        self.secretStore = secretStore
        self.defaults = defaults
        self.isBootstrapping = true

        self.baseURLString = defaults.string(forKey: DefaultsKey.baseURL)
            ?? DeepSeekConfiguration.defaultBaseURL.absoluteString
        self.modelName = defaults.string(forKey: DefaultsKey.modelName)
            ?? DeepSeekConfiguration.defaultModel

        if let rawProvider = defaults.string(forKey: DefaultsKey.agentBrainProvider),
           let parsedProvider = AgentBrainProvider(rawValue: rawProvider) {
            self.agentBrainProvider = parsedProvider
        } else {
            self.agentBrainProvider = .qwenOmniRealtime
        }

        self.qwenWorkspaceID = defaults.string(forKey: DefaultsKey.qwenWorkspaceID) ?? ""

        if let rawRegion = defaults.string(forKey: DefaultsKey.qwenRegion),
           let parsedRegion = QwenRegion(rawValue: rawRegion) {
            self.qwenRegion = parsedRegion
        } else {
            self.qwenRegion = .beijing
        }

        self.qwenCustomWSSURL = defaults.string(forKey: DefaultsKey.qwenCustomWSSURL) ?? ""
        let storedVoice = defaults.string(forKey: DefaultsKey.qwenVoice) ?? ""
        self.qwenVoice = QwenRealtimeConfiguration.normalizedTTSVoice(storedVoice)

        if let rawMode = defaults.string(forKey: DefaultsKey.directorMode),
           let parsedMode = DirectorOperatingMode(rawValue: rawMode) {
            self.directorMode = parsedMode
        } else {
            self.directorMode = .autoPatrol
        }

        let storedInterval = defaults.object(forKey: DefaultsKey.autoPatrolInterval) as? Double
        self.autoPatrolInterval = min(max(storedInterval ?? 2.5, 1.5), 10.0)

        if defaults.object(forKey: DefaultsKey.darkroomThinkingEnabled) != nil {
            self.enableDarkroomThinking = defaults.bool(forKey: DefaultsKey.darkroomThinkingEnabled)
        } else {
            self.enableDarkroomThinking = true
        }

        if let rawEffort = defaults.string(forKey: DefaultsKey.darkroomReasoningEffort),
           let parsedEffort = DeepSeekThinkingConfig.ReasoningEffort(rawValue: rawEffort) {
            self.darkroomReasoningEffort = parsedEffort
        } else {
            self.darkroomReasoningEffort = .low
        }

        if defaults.object(forKey: DefaultsKey.preferProRAW) != nil {
            self.preferProRAW = defaults.bool(forKey: DefaultsKey.preferProRAW)
        } else {
            self.preferProRAW = false
        }

        if defaults.object(forKey: DefaultsKey.isProMode) != nil {
            self.isProMode = defaults.bool(forKey: DefaultsKey.isProMode)
        } else {
            self.isProMode = false
        }

        if defaults.object(forKey: DefaultsKey.hapticsEnabled) != nil {
            self.enableHaptics = defaults.bool(forKey: DefaultsKey.hapticsEnabled)
        } else {
            self.enableHaptics = true
        }

        if defaults.object(forKey: DefaultsKey.showGridOverlay) != nil {
            self.showGridOverlay = defaults.bool(forKey: DefaultsKey.showGridOverlay)
        } else {
            self.showGridOverlay = false
        }

        if defaults.object(forKey: DefaultsKey.mirrorFrontCameraPhotosV2) != nil {
            self.mirrorFrontCameraPhotos = defaults.bool(forKey: DefaultsKey.mirrorFrontCameraPhotosV2)
        } else {
            self.mirrorFrontCameraPhotos = false
        }

        self.isBootstrapping = false
    }

    // MARK: - Async Keychain Hydration & Persistence

    /// Loads both DeepSeek and Bailian Qwen API Keys off the main thread so cold-start camera preview stays < 0.5s.
    public func loadAPIKeyAsync() async {
        let store = self.secretStore
        let loaded: Result<(deepseek: String?, qwen: String?), Error> = await Task.detached(priority: .utility) {
            do {
                let ds = try store.readDeepSeekAPIKey()
                let qw = try store.readQwenAPIKey()
                return .success((deepseek: ds, qwen: qw))
            } catch {
                return .failure(error)
            }
        }.value

        switch loaded {
        case .success(let keys):
            self.apiKey = keys.deepseek?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.qwenAPIKey = keys.qwen?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.lastKeychainError = nil
        case .failure(let error):
            self.lastKeychainError = error.localizedDescription
        }
        self.hasLoadedAPIKey = true
    }

    /// Saves (or deletes when empty) the Bailian Qwen DashScope API Key securely in Keychain.
    @discardableResult
    public func saveQwenAPIKey(_ newKey: String) -> Bool {
        let trimmed = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                try secretStore.deleteQwenAPIKey()
                self.qwenAPIKey = ""
            } else {
                try secretStore.saveQwenAPIKey(trimmed)
                self.qwenAPIKey = trimmed
            }
            self.lastKeychainError = nil
            self.hasLoadedAPIKey = true
            return true
        } catch {
            self.lastKeychainError = error.localizedDescription
            return false
        }
    }

    /// Deletes the stored Bailian Qwen API Key from Keychain.
    public func clearQwenAPIKey() {
        _ = saveQwenAPIKey("")
    }

    /// Saves (or deletes when empty) the DeepSeek API Key securely in Keychain.
    @discardableResult
    public func saveAPIKey(_ newKey: String) -> Bool {
        let trimmed = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                try secretStore.deleteDeepSeekAPIKey()
                self.apiKey = ""
            } else {
                try secretStore.saveDeepSeekAPIKey(trimmed)
                self.apiKey = trimmed
            }
            self.lastKeychainError = nil
            self.hasLoadedAPIKey = true
            return true
        } catch {
            self.lastKeychainError = error.localizedDescription
            return false
        }
    }

    /// Deletes the stored DeepSeek API Key from Keychain.
    public func clearAPIKey() {
        _ = saveAPIKey("")
    }

    // MARK: - Derived Configuration & Client Factory

    public var hasAPIKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var hasQwenAPIKey: Bool {
        !qwenAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var hasQwenRealtimeCredentials: Bool {
        hasQwenAPIKey && makeQwenRealtimeConfiguration().isConfigured
    }

    /// True when the user has configured EITHER Bailian Qwen OR DeepSeek credentials,
    /// unlocking single-key AI Darkroom (`✦ 一拍三境`), Film DNA, Burst Picker, and Director (`VETO-4`).
    public var hasConfiguredAIKey: Bool {
        hasAPIKey || hasQwenRealtimeCredentials
    }

    /// Routes the unified multimodal client (`FuguangAgentRuntime`, Darkroom `一拍三境`, Film DNA,
    /// Burst Picker, Director) through Bailian `qwen3-vl-plus` (`/compatible-mode/v1/chat/completions`,
    /// `enable_thinking: false`) whenever Bailian is selected OR no separate DeepSeek key exists.
    public var usesBailianForDarkroom: Bool {
        if agentBrainProvider == .qwenOmniRealtime && hasQwenRealtimeCredentials {
            return true
        }
        return !hasAPIKey && hasQwenRealtimeCredentials
    }

    public func makeQwenRealtimeConfiguration() -> QwenRealtimeConfiguration {
        QwenRealtimeConfiguration(
            workspaceID: qwenWorkspaceID,
            region: qwenRegion,
            customWebSocketURLString: qwenCustomWSSURL,
            model: QwenRealtimeConfiguration.defaultVisionCriticModel,
            voice: QwenRealtimeConfiguration.normalizedTTSVoice(qwenVoice),
            visionCriticModel: QwenRealtimeConfiguration.defaultVisionCriticModel
        )
    }

    public var resolvedBaseURL: URL {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = URL(string: trimmed),
           let scheme = parsed.scheme?.lowercased(),
           (scheme == "https" || scheme == "http"),
           parsed.host != nil {
            return parsed
        }
        return DeepSeekConfiguration.defaultBaseURL
    }

    public var resolvedModelName: String {
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? DeepSeekConfiguration.defaultModel : trimmed
    }

    /// Explicit Bailian compatible-mode configuration (`qwen3-vl-plus` -> `qwen-vl-max` -> `qwen3.8-max`,
    /// `enable_thinking: false`, `omitThinkingPayload: true`).
    public func makeBailianMultimodalConfiguration() -> DeepSeekConfiguration? {
        guard let bailianURL = try? makeQwenRealtimeConfiguration().resolveCompatibleChatCompletionsURL() else {
            return nil
        }
        return DeepSeekConfiguration(
            baseURL: bailianURL,
            model: QwenRealtimeConfiguration.defaultVisionCriticModel,
            directorTimeout: 18.0,
            darkroomTimeout: 30.0,
            burstTimeout: 30.0,
            connectionTestTimeout: 10.0,
            darkroomReasoningEffort: darkroomReasoningEffort,
            agentTimeout: 15.0,
            omitThinkingPayload: true,
            enableThinkingOverride: false,
            fallbackModels: QwenRealtimeConfiguration.visionCriticFallbackModels
        )
    }

    /// Explicit DeepSeek V4.1 Flash fallback configuration.
    public var deepSeekFallbackConfiguration: DeepSeekConfiguration {
        DeepSeekConfiguration(
            baseURL: resolvedBaseURL,
            model: resolvedModelName,
            directorTimeout: DeepSeekConfiguration().directorTimeout,
            darkroomTimeout: 25.0,
            burstTimeout: 25.0,
            connectionTestTimeout: 10.0,
            darkroomReasoningEffort: darkroomReasoningEffort,
            agentTimeout: 15.0,
            omitThinkingPayload: false,
            enableThinkingOverride: nil,
            fallbackModels: []
        )
    }

    public var deepSeekConfiguration: DeepSeekConfiguration {
        if usesBailianForDarkroom, let bailianConfig = makeBailianMultimodalConfiguration() {
            return bailianConfig
        }
        return deepSeekFallbackConfiguration
    }

    /// Builds a `DeepSeekClient` wired to this settings store's Keychain and current configuration.
    public func makeDeepSeekClient() -> DeepSeekClient {
        DeepSeekClient(
            secretStore: secretStore,
            configuration: deepSeekConfiguration
        )
    }

    /// Builds an isolated `DeepSeekClient` targeting the DeepSeek fallback endpoint (for Advanced connection test).
    public func makeDeepSeekFallbackClient() -> DeepSeekClient {
        DeepSeekClient(
            secretStore: secretStore,
            configuration: deepSeekFallbackConfiguration
        )
    }

    /// Synchronizes an existing shared `DeepSeekClient` with the active Bailian Route-A (`qwen3-vl-plus`)
    /// or DeepSeek V4.1 Flash configuration and corresponding Keychain credential.
    public func syncClient(_ client: DeepSeekClient) async {
        await client.updateConfiguration(deepSeekConfiguration)
        if usesBailianForDarkroom {
            await client.updateAPIKey(qwenAPIKey)
        } else if hasAPIKey {
            await client.updateAPIKey(apiKey)
        } else if hasQwenRealtimeCredentials {
            await client.updateAPIKey(qwenAPIKey)
        } else {
            await client.updateAPIKey(nil)
        }
    }

    /// Resets endpoint & model settings to DeepSeek V4.1 Flash production defaults.
    public func resetAPIEndpointDefaults() {
        baseURLString = DeepSeekConfiguration.defaultBaseURL.absoluteString
        modelName = DeepSeekConfiguration.defaultModel
        enableDarkroomThinking = true
        darkroomReasoningEffort = .low
    }
}
