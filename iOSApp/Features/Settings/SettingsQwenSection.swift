import FuguangCore
import SwiftUI

/// Top section in `SettingsView` configuring the AI Cameraman brain backend:
/// Alibaba Cloud Bailian `qwen3.8-omni-flash-realtime` (default full-duplex audio+video+tools)
/// or DeepSeek V4.1 Flash fallback, with 1-tap live WebSocket connection test.
@MainActor
internal struct SettingsQwenSection: View {
    @ObservedObject var settings: AppSettings
    @Binding var qwenAPIKeyDraft: String
    let onCredentialsSaved: () -> Void

    @State private var revealQwenKey: Bool = false
    @State private var isTestingRealtime: Bool = false
    @State private var testState: RealtimeTestState = .idle

    private enum RealtimeTestState: Equatable {
        case idle
        case success(message: String, latencyMs: Int)
        case failure(String)
    }

    private enum VoiceOption: String, CaseIterable, Identifiable {
        case tina = "Tina"
        case longanlingxin = "longanlingxin"
        case custom = "__custom__"

        var id: String { rawValue }

        var label: String {
            switch self {
            case .tina: return "Tina（推荐 · 自然干练）"
            case .longanlingxin: return "longanlingxin（灵动女声）"
            case .custom: return "自定义音色 ID"
            }
        }
    }

    private var selectedVoiceOption: VoiceOption {
        let trimmed = settings.qwenVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == VoiceOption.tina.rawValue || trimmed.isEmpty {
            return .tina
        }
        if trimmed == VoiceOption.longanlingxin.rawValue {
            return .longanlingxin
        }
        return .custom
    }

    var body: some View {
        Section {
            Picker("实时摄影大脑", selection: $settings.agentBrainProvider) {
                Text("通义 Qwen-Omni 实时 (推荐)").tag(AgentBrainProvider.qwenOmniRealtime)
                Text("DeepSeek V4.1 Flash").tag(AgentBrainProvider.deepseekFlash)
            }

            if settings.agentBrainProvider == .qwenOmniRealtime {
                qwenCredentialsFields
            } else {
                Text("当前 AI 摄影师使用 DeepSeek 轮询模式，可在下方「AI 密钥与连接」填写 DeepSeek API Key。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("AI 摄影师大脑")
        } footer: {
            if settings.agentBrainProvider == .qwenOmniRealtime {
                Text("通义 Qwen-Omni 实时模式支持 16kHz/24kHz 原生全双工语音、1 FPS 实时看画面与随时开口打断，密钥仅加密保存在本机钥匙串。")
            }
        }
    }

    @ViewBuilder
    private var qwenCredentialsFields: some View {
        // 1. Bailian DashScope API Key (Keychain)
        HStack(spacing: 8) {
            Group {
                if revealQwenKey {
                    TextField("sk-...（阿里云百炼 API Key）", text: $qwenAPIKeyDraft)
                } else {
                    SecureField("sk-...（阿里云百炼 API Key）", text: $qwenAPIKeyDraft)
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
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(revealQwenKey ? "隐藏百炼密钥" : "显示百炼密钥")
        }

        // 2. Bailian Region
        Picker("服务地域", selection: $settings.qwenRegion) {
            ForEach(QwenRegion.allCases, id: \.self) { region in
                Text(region.displayName).tag(region)
            }
        }

        // 3. Dedicated Workspace ID or Custom WSS URL
        if settings.qwenRegion == .custom {
            VStack(alignment: .leading, spacing: 4) {
                Text("自定义实时 WebSocket 地址")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("wss://llm-xxxx.cn-beijing.maas.aliyuncs.com/api-ws/v1/realtime", text: $settings.qwenCustomWSSURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.caption, design: .monospaced))
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                TextField("业务空间 ID（例如 llm-xxxxxxxx）", text: $settings.qwenWorkspaceID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.callout, design: .monospaced))
                Text("在阿里云百炼控制台左上角切换业务空间即可看到 llm-xxxxxxxx")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }

        // 4. Voice Selector + Optional Custom Voice ID
        Picker(
            "导演音色",
            selection: Binding<VoiceOption>(
                get: { selectedVoiceOption },
                set: { option in
                    switch option {
                    case .tina:
                        settings.qwenVoice = VoiceOption.tina.rawValue
                    case .longanlingxin:
                        settings.qwenVoice = VoiceOption.longanlingxin.rawValue
                    case .custom:
                        if selectedVoiceOption != .custom {
                            settings.qwenVoice = "Cherry"
                        }
                    }
                }
            )
        ) {
            ForEach(VoiceOption.allCases) { option in
                Text(option.label).tag(option)
            }
        }

        if selectedVoiceOption == .custom {
            TextField("输入自定义音色名（如 Cherry / Serena）", text: $settings.qwenVoice)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.callout, design: .monospaced))
        }

        // 5. One-Tap Live WebSocket Handshake Test
        Button {
            Task { await saveAndTestRealtimeConnection() }
        } label: {
            HStack {
                if isTestingRealtime {
                    ProgressView()
                        .tint(Color("AccentColor"))
                } else {
                    Image(systemName: "bolt.horizontal.circle.fill")
                        .foregroundStyle(Color("AccentColor"))
                }
                Text(isTestingRealtime ? "正在握手测试通义实时服务…" : "测试实时连接")
                    .fontWeight(.semibold)
                Spacer()
                if settings.hasQwenRealtimeCredentials && !isTestingRealtime {
                    Text("已配置")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(red: 0.28, green: 0.90, blue: 0.56))
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(isTestingRealtime)

        switch testState {
        case .idle:
            EmptyView()
        case .success(let message, let latencyMs):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color(red: 0.28, green: 0.90, blue: 0.56))
                Text("\(message)（\(latencyMs) ms）")
                    .font(.caption)
                    .foregroundStyle(Color(red: 0.28, green: 0.90, blue: 0.56))
            }
        case .failure(let message):
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func saveAndTestRealtimeConnection() async {
        let trimmed = qwenAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != settings.qwenAPIKey {
            _ = settings.saveQwenAPIKey(trimmed)
        }
        onCredentialsSaved()

        guard !trimmed.isEmpty else {
            testState = .failure("请先输入阿里云百炼 API Key")
            return
        }

        let config = settings.makeQwenRealtimeConfiguration()
        isTestingRealtime = true
        testState = .idle
        defer { isTestingRealtime = false }

        let start = Date()
        do {
            let message = try await QwenRealtimeSessionController.testConnection(
                configuration: config,
                apiKey: trimmed,
                timeoutSeconds: 8.0
            )
            let elapsedMs = max(1, Int((Date().timeIntervalSince(start) * 1000.0).rounded()))
            testState = .success(message: message, latencyMs: elapsedMs)
        } catch {
            testState = .failure(error.localizedDescription)
        }
    }
}
