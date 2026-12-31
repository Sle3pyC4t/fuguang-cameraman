import FuguangCore
import SwiftUI

/// Consumer-grade primary AI setup section in `SettingsView` (`VETO-7`):
/// - Single clean key setup powering AI Photographer, `一拍三境`, AI Darkroom, and Director.
/// - Friendly plain-Chinese voice labels (ZERO raw internal voice IDs like `longanlingxin`!).
/// - Honest saved/unsaved status badge & `>= 44×44pt` HIG touch targets.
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

    private enum ConsumerVoicePreset: String, CaseIterable, Identifiable {
        case tina = "Tina"
        case lingxin = "longanlingxin"

        var id: String { rawValue }

        var displayTitle: String {
            switch self {
            case .tina: return "甜美自然 · Tina（推荐）"
            case .lingxin: return "温暖磁性 · 凌心"
            }
        }
    }

    private var hasUnsavedDraft: Bool {
        qwenAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines) != settings.qwenAPIKey
    }

    private var selectedVoicePreset: ConsumerVoicePreset {
        let trimmed = settings.qwenVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == ConsumerVoicePreset.lingxin.rawValue {
            return .lingxin
        }
        return .tina
    }

    var body: some View {
        Section {
            // 1. Clean API Key Row with honest status + 44×44 eye button
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("AI 密钥")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if hasUnsavedDraft {
                        Label("未保存", systemImage: "pencil.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    } else if case .success(_, let latencyMs) = testState {
                        Label("已连接 (\(latencyMs)ms)", systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color(red: 0.28, green: 0.90, blue: 0.56))
                    } else if settings.hasQwenRealtimeCredentials {
                        Label("已配置", systemImage: "lock.shield.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color(red: 0.28, green: 0.90, blue: 0.56))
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

            // 2. Workspace ID (only needed when not using custom WSS)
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

            // 3. Plain-Chinese Photographer Voice Picker (ZERO raw internal voice IDs!)
            Picker(
                "摄影师声音",
                selection: Binding<ConsumerVoicePreset>(
                    get: { selectedVoicePreset },
                    set: { settings.qwenVoice = $0.rawValue }
                )
            ) {
                ForEach(ConsumerVoicePreset.allCases) { preset in
                    Text(preset.displayTitle).tag(preset)
                }
            }

            // 4. One-Tap Save & Test Connection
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
                    Text(isTestingRealtime ? "正在测试连接…" : "保存并测试连接")
                        .fontWeight(.semibold)
                    Spacer()
                }
                .frame(minHeight: 36)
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
        } header: {
            Text("扶光 AI 摄影师")
        } footer: {
            Text("只需配置这 1 个密钥，即可同时开启实时语音摄影师、一拍三境洗片与智能修图；密钥仅加密保存在本机钥匙串。")
        }
    }

    private func saveAndTestRealtimeConnection() async {
        let trimmed = qwenAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != settings.qwenAPIKey {
            _ = settings.saveQwenAPIKey(trimmed)
        }
        onCredentialsSaved()

        guard !trimmed.isEmpty else {
            testState = .failure("请先输入 API Key")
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
