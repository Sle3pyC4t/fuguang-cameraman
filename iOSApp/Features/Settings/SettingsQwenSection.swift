import FuguangCore
import SwiftUI

/// V6.0 Route-A Consumer Primary AI Setup Section (`SettingsView`):
/// - Single Bailian API Key + Space ID powering `qwen3-vl-plus` Function Calling, `qwen3-tts-flash`
///   streaming human voice, Darkroom `一拍三境`, Film DNA, and Director.
/// - Official friendly Chinese voices (`Cherry` / `Serena` / `Ethan` / `Chelsie`).
/// - 1-Tap Dual-Brain Probe testing BOTH `probeMultimodalAgentConnection()` AND `QwenTTSClient.probeTTS(...)`
///   with exact real latencies!
@MainActor
internal struct SettingsQwenSection: View {
    @ObservedObject var settings: AppSettings
    @Binding var qwenAPIKeyDraft: String
    let deepSeekClient: DeepSeekClient?
    let onCredentialsSaved: () -> Void

    @State private var revealQwenKey: Bool = false
    @State private var isTestingConnection: Bool = false
    @State private var testState: DualBrainTestState = .idle

    private enum DualBrainTestState: Equatable {
        case idle
        case success(String)
        case partialWarning(String)
        case failure(String)
    }

    private var hasUnsavedDraft: Bool {
        qwenAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines) != settings.qwenAPIKey
    }

    private var normalizedVoiceID: String {
        QwenRealtimeConfiguration.normalizedTTSVoice(settings.qwenVoice)
    }

    var body: some View {
        Section {
            // 1. Clean API Key Row with honest status + 44×44 eye toggle
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("AI 密钥")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if hasUnsavedDraft {
                        Label("未保存", systemImage: "pencil.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(FuguangColor.opticalAmber)
                    } else if case .success = testState {
                        Label("双通道已连通", systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(FuguangColor.opticalJade)
                    } else if settings.hasQwenRealtimeCredentials {
                        Label("已配置", systemImage: "lock.shield.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(FuguangColor.opticalJade)
                    } else {
                        Label("未配置", systemImage: "info.circle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 4) {
                    Group {
                        if revealQwenKey {
                            TextField("输入百炼 API Key (sk-...)", text: $qwenAPIKeyDraft)
                        } else {
                            SecureField("输入百炼 API Key (sk-...)", text: $qwenAPIKeyDraft)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.callout, design: .monospaced))

                    Button {
                        revealQwenKey.toggle()
                    } label: {
                        Image(systemName: revealQwenKey ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(revealQwenKey ? "隐藏密钥" : "显示密钥")
                }
            }

            // 2. Workspace ID (when using Beijing / Singapore regional endpoint)
            if settings.qwenRegion != .custom {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("空间 ID（如 llm-xxxxxxxx）", text: $settings.qwenWorkspaceID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.callout, design: .monospaced))
                    Text("在百炼控制台左上角切换空间即可复制 llm-xxxxxxxx")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            // 3. Official `qwen3-tts-flash` Human Photographer Voice Picker
            Picker(
                "摄影师声音",
                selection: Binding<String>(
                    get: { normalizedVoiceID },
                    set: { settings.qwenVoice = QwenRealtimeConfiguration.normalizedTTSVoice($0) }
                )
            ) {
                ForEach(QwenRealtimeConfiguration.officialTTSVoices, id: \.id) { voice in
                    Text("\(voice.displayName) (\(voice.id))").tag(voice.id)
                }
            }

            // 4. One-Tap Dual-Brain Live Probe (`qwen3-vl-plus` Vision + `qwen3-tts-flash` Streaming Voice)
            Button {
                Task { await saveAndTestDualBrainConnection() }
            } label: {
                HStack {
                    if isTestingConnection {
                        ProgressView()
                            .tint(FuguangColor.brassGold)
                    } else {
                        Image(systemName: "bolt.horizontal.circle.fill")
                            .foregroundStyle(FuguangColor.brassGold)
                    }
                    Text(isTestingConnection ? "正在检测视觉大脑与真人语音…" : "保存并测试连接")
                        .fontWeight(.semibold)
                    Spacer()
                }
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .disabled(isTestingConnection)

            switch testState {
            case .idle:
                EmptyView()
            case .success(let message):
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(FuguangColor.opticalJade)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(FuguangColor.opticalJade)
                }
            case .partialWarning(let message):
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(FuguangColor.opticalAmber)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(FuguangColor.opticalAmber)
                }
            case .failure(let message):
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(FuguangColor.opticalCrimson)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(FuguangColor.opticalCrimson)
                }
            }
        } header: {
            Text("扶光 AI 摄影师")
        } footer: {
            Text("1 个百炼密钥同时驱动视觉摄影师（qwen3-vl-plus）、自然真人语音（qwen3-tts-flash）与暗房一拍三境；密钥仅加密保存在本机钥匙串。")
        }
    }

    private func saveAndTestDualBrainConnection() async {
        let trimmed = qwenAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != settings.qwenAPIKey {
            _ = settings.saveQwenAPIKey(trimmed)
        }
        onCredentialsSaved()

        guard !trimmed.isEmpty else {
            testState = .failure("请先输入阿里云百炼 API Key")
            return
        }

        let qwenConfig = settings.makeQwenRealtimeConfiguration()
        guard let bailianClientConfig = settings.makeBailianMultimodalConfiguration() else {
            testState = .failure("请先填写有效的百炼业务空间 ID（如 llm-xxxxxxxx）或自定义域名")
            return
        }

        isTestingConnection = true
        testState = .idle
        defer { isTestingConnection = false }

        let probeClient = DeepSeekClient(secretStore: settings.secretStore, configuration: bailianClientConfig)
        await probeClient.updateAPIKey(trimmed)
        let ttsClient = QwenTTSClient()

        async let visionProbe: Result<(model: String, latencyMs: Int), Error> = {
            do {
                return .success(try await probeClient.probeMultimodalAgentConnection(timeoutSeconds: 8.0))
            } catch {
                return .failure(error)
            }
        }()

        async let ttsProbe: Result<Int, Error> = {
            do {
                return .success(try await ttsClient.probeTTS(configuration: qwenConfig, apiKey: trimmed, timeoutSeconds: 8.0))
            } catch {
                return .failure(error)
            }
        }()

        let (visionRes, ttsRes) = await (visionProbe, ttsProbe)

        if let shared = deepSeekClient {
            await settings.syncClient(shared)
        }

        switch (visionRes, ttsRes) {
        case (.success(let vision), .success(let ttsMs)):
            testState = .success("视觉大脑(\(vision.model)) \(vision.latencyMs)ms ✓ · 真人语音(qwen3-tts-flash) \(ttsMs)ms ✓")
        case (.success(let vision), .failure(let ttsErr)):
            testState = .partialWarning("视觉大脑(\(vision.model)) \(vision.latencyMs)ms ✓ · 真人语音失败（将降级系统语音）：\(ttsErr.localizedDescription)")
        case (.failure(let visionErr), .success(let ttsMs)):
            testState = .failure("视觉大脑连接失败：\(visionErr.localizedDescription)（真人语音 \(ttsMs)ms ✓）")
        case (.failure(let visionErr), .failure(let ttsErr)):
            testState = .failure("视觉大脑失败：\(visionErr.localizedDescription)\n真人语音失败：\(ttsErr.localizedDescription)")
        }
    }
}
