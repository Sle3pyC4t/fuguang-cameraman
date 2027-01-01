import FuguangCore
import SwiftUI
@preconcurrency import UIKit

/// V5.2 Consumer-Grade Settings (`VETO-7`):
/// - Top level shows ONLY clean consumer essentials:
///   (1) 扶光 AI 摄影师 (single key + friendly voice + 1-tap test),
///   (2) 拍摄习惯 (haptics, mechanical sound, grid, selfie mirror, auto guidance),
///   (3) Collapsed `高级与开发者选项` DisclosureGroup tucking DeepSeek fallback, Custom WSS,
///       SideStore source, ProRAW, Hardware Inspector, and redacted Diagnostics cleanly out of sight!
@MainActor
public struct SettingsView: View {
    @ObservedObject public var settings: AppSettings
    @ObservedObject public var updateChecker: AppUpdateChecker
    public let capabilities: CameraCapabilityProfile
    public let deepSeekClient: DeepSeekClient?
    public let onSettingsChanged: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var apiKeyDraft: String = ""
    @State private var qwenAPIKeyDraft: String = ""
    @State private var revealAPIKey: Bool = false
    @State private var isTestingDeepSeek: Bool = false
    @State private var deepSeekTestState: DeepSeekTestState = .idle
    @State private var showAdvancedDeveloperOptions: Bool = false
    @State private var diagnosticsFeedback: String?
    @AppStorage("fuguang.enableSoundEffects") private var enableSoundEffects: Bool = true

    private enum DeepSeekTestState: Equatable {
        case idle
        case success(latencyMs: Int)
        case failure(String)
    }

    public init(
        settings: AppSettings,
        updateChecker: AppUpdateChecker = AppUpdateChecker(),
        capabilities: CameraCapabilityProfile,
        deepSeekClient: DeepSeekClient? = nil,
        onSettingsChanged: (() -> Void)? = nil
    ) {
        self.settings = settings
        self.updateChecker = updateChecker
        self.capabilities = capabilities
        self.deepSeekClient = deepSeekClient
        self.onSettingsChanged = onSettingsChanged
    }

    public var body: some View {
        NavigationStack {
            Form {
                brandHeaderSection

                if let update = updateChecker.availableUpdate {
                    updateAvailableSection(update)
                }

                SettingsQwenSection(
                    settings: settings,
                    qwenAPIKeyDraft: $qwenAPIKeyDraft,
                    deepSeekClient: deepSeekClient,
                    onCredentialsSaved: {
                        syncActiveClientAsync()
                        onSettingsChanged?()
                    }
                )
                .listRowBackground(FuguangColor.obsidianRow)

                shootingExperienceSection
                    .listRowBackground(FuguangColor.obsidianRow)

                advancedAndDeveloperSection
                    .listRowBackground(FuguangColor.obsidianRow)
            }
            .scrollContentBackground(.hidden)
            .background(FuguangColor.obsidianCanvas.ignoresSafeArea())
            .tint(FuguangColor.brassGold)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        persistKeysIfModified()
                        onSettingsChanged?()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                apiKeyDraft = settings.apiKey
                qwenAPIKeyDraft = settings.qwenAPIKey
                FuguangSoundEngine.shared.setEnabled(enableSoundEffects)
            }
            .onChange(of: enableSoundEffects) { _, enabled in
                FuguangSoundEngine.shared.setEnabled(enabled)
            }
            .onChange(of: settings.qwenWorkspaceID) { _, _ in
                syncActiveClientAsync()
            }
            .onChange(of: settings.qwenRegion) { _, _ in
                syncActiveClientAsync()
            }
            .onChange(of: settings.qwenCustomWSSURL) { _, _ in
                syncActiveClientAsync()
            }
            .onChange(of: settings.agentBrainProvider) { _, _ in
                syncActiveClientAsync()
            }
            .onDisappear {
                persistKeysIfModified()
                onSettingsChanged?()
            }
            .task {
                if !settings.hasLoadedAPIKey {
                    await settings.loadAPIKeyAsync()
                    apiKeyDraft = settings.apiKey
                    qwenAPIKeyDraft = settings.qwenAPIKey
                    syncActiveClientAsync()
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Editorial Brand Lockup Header

    private var brandHeaderSection: some View {
        Section {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(FuguangColor.obsidianSurface)
                        .frame(width: 44, height: 44)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(FuguangColor.accentHairline(FuguangColor.brassGold), lineWidth: 0.8)
                        )
                    Image(systemName: "camera.aperture")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(FuguangColor.brassGold)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("扶光")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(FuguangColor.ivoryShutter)
                        Text("FUGUANG")
                            .font(FuguangFont.opticalReadout(size: 10.5, weight: .semibold))
                            .tracking(1.4)
                            .foregroundStyle(FuguangColor.brassGold)
                    }
                    Text("私人 AI 摄影师 · \(updateChecker.currentVersionDisplay)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.vertical, 2)
        }
        .listRowBackground(FuguangColor.obsidianRow)
    }

    // MARK: - Section 0: Available Update Banner (Shown only when an update exists)

    private func updateAvailableSection(_ update: AvailableAppUpdate) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color("AccentColor"))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("发现新版本 v\(update.version)")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                        Text("当前版本 \(updateChecker.currentVersionDisplay)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if !update.releaseNotes.isEmpty {
                    Text(update.releaseNotes)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(3)
                }

                Button {
                    updateChecker.openSideStoreUpdate()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.bold))
                        Text("发现新版本 v\(update.version) → 一键更新")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Section 2: Consumer Shooting Habits

    private var shootingExperienceSection: some View {
        Section {
            Toggle("震动反馈", isOn: $settings.enableHaptics)

            Toggle(isOn: $enableSoundEffects) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("机械快门微声")
                    Text("轻柔的镜头拨盘与快门声，遵循系统静音键")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle("九宫格构图参考线", isOn: $settings.showGridOverlay)

            Toggle(isOn: $settings.mirrorFrontCameraPhotos) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("镜像前置自拍")
                    Text("关闭时自动纠正文字左右翻转（推荐）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: Binding(
                get: { settings.isAutoGuidanceEnabled },
                set: { settings.isAutoGuidanceEnabled = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自由拍自动构图引导")
                    Text("在自由拍模式下举稳手机自动提示构图方向")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $settings.isProMode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("专业摄影师模式")
                    Text("开启后可手动切换光圈、RAW 格式与展开全部调色滑杆")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("拍摄习惯")
        }
    }

    // MARK: - Section 3: Collapsed Advanced & Developer Options (`VETO-7`)

    private var advancedAndDeveloperSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showAdvancedDeveloperOptions) {
                // 1. Brain Provider, Region & Custom Endpoint
                Picker("AI 摄影师引擎", selection: $settings.agentBrainProvider) {
                    Text(AgentBrainProvider.qwenOmniRealtime.displayName).tag(AgentBrainProvider.qwenOmniRealtime)
                    Text(AgentBrainProvider.deepseekFlash.displayName).tag(AgentBrainProvider.deepseekFlash)
                }

                Picker("服务地域", selection: $settings.qwenRegion) {
                    ForEach(QwenRegion.allCases, id: \.self) { region in
                        Text(region.displayName).tag(region)
                    }
                }

                if settings.qwenRegion == .custom {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("自定义百炼兼容接口域名")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("https://llm-xxxx.cn-beijing.maas.aliyuncs.com", text: $settings.qwenCustomWSSURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.caption, design: .monospaced))
                    }
                }

                // 2. DeepSeek Fallback Credentials (optional)
                VStack(alignment: .leading, spacing: 6) {
                    Text("DeepSeek 备选密钥（选填）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Group {
                            if revealAPIKey {
                                TextField("sk-...（不填则自动复用上方密钥）", text: $apiKeyDraft)
                            } else {
                                SecureField("sk-...（不填则自动复用上方密钥）", text: $apiKeyDraft)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.callout, design: .monospaced))

                        Button {
                            revealAPIKey.toggle()
                        } label: {
                            Image(systemName: revealAPIKey ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    Task { await saveAndTestDeepSeekConnection() }
                } label: {
                    HStack {
                        if isTestingDeepSeek {
                            ProgressView().padding(.trailing, 4)
                            Text("正在测试 DeepSeek 备选连接…")
                        } else {
                            Label("测试 DeepSeek 备选连接", systemImage: "checkmark.shield")
                        }
                        Spacer()
                        if case .success(let ms) = deepSeekTestState {
                            Text("\(ms)ms")
                                .font(FuguangFont.opticalReadout(size: 11, weight: .semibold))
                                .foregroundStyle(FuguangColor.opticalJade)
                        }
                    }
                }
                .disabled(isTestingDeepSeek)

                if case .failure(let message) = deepSeekTestState {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if settings.hasAPIKey {
                    Button("清除 DeepSeek 备选密钥", role: .destructive) {
                        apiKeyDraft = ""
                        settings.clearAPIKey()
                        deepSeekTestState = .idle
                        syncActiveClientAsync()
                    }
                    .font(.caption)
                }

                // 3. Subpage for Endpoint, Thinking, ProRAW & Hardware Inspector
                NavigationLink {
                    AdvancedSettingsSubpage(
                        settings: settings,
                        capabilities: capabilities,
                        deepSeekClient: deepSeekClient
                    )
                } label: {
                    Label("接口参数与镜头能力探测", systemImage: "slider.horizontal.3")
                }

                // 4. App Version & SideStore Update Tools
                HStack {
                    Text("当前版本")
                    Spacer()
                    Text(updateChecker.currentVersionDisplay)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Button {
                    Task { await updateChecker.checkForUpdates(silent: false) }
                } label: {
                    HStack {
                        if updateChecker.isChecking {
                            ProgressView().padding(.trailing, 4)
                            Text("正在检查更新…")
                        } else {
                            Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                        }
                        Spacer()
                        if let message = updateChecker.lastCheckMessage, !updateChecker.isChecking {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(updateChecker.availableUpdate != nil ? Color("AccentColor") : .secondary)
                        }
                    }
                }
                .disabled(updateChecker.isChecking)

                Button {
                    updateChecker.openSideStoreUpdate()
                } label: {
                    Label("导入 SideStore 更新源", systemImage: "arrow.up.forward.app")
                }

                // 5. Redacted Diagnostics Logs
                Button {
                    let text = FuguangLog.exportDiagnosticsText(appVersion: updateChecker.currentVersionDisplay)
                    UIPasteboard.general.string = text
                    showDiagnosticsFeedback("已复制脱敏诊断日志")
                } label: {
                    Label("复制最近诊断日志", systemImage: "doc.on.doc")
                }

                Button(role: .destructive) {
                    FuguangLog.clearBuffer()
                    showDiagnosticsFeedback("已清空本地诊断日志")
                } label: {
                    Label("清空诊断日志", systemImage: "trash")
                }

                if let feedback = diagnosticsFeedback {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(FuguangColor.opticalJade)
                        Text(feedback)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } label: {
                Label("高级与开发者选项", systemImage: "wrench.and.screwdriver")
                    .font(.subheadline.weight(.medium))
            }
        } footer: {
            Text("扶光 \(updateChecker.currentVersionDisplay) · 备选引擎、自定义端点、SideStore 更新与脱敏日志已收纳入高级选项。")
        }
    }

    // MARK: - Actions

    private func showDiagnosticsFeedback(_ message: String) {
        diagnosticsFeedback = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if diagnosticsFeedback == message {
                withAnimation(.easeOut(duration: 0.2)) {
                    diagnosticsFeedback = nil
                }
            }
        }
    }

    private func persistKeysIfModified() {
        let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != settings.apiKey {
            _ = settings.saveAPIKey(trimmed)
        }
        let trimmedQwen = qwenAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedQwen != settings.qwenAPIKey {
            _ = settings.saveQwenAPIKey(trimmedQwen)
        }
        // Always sync DeepSeekClient so Bailian workspace/region/WSS edits immediately propagate to Darkroom!
        syncActiveClientAsync()
    }

    private func syncActiveClientAsync() {
        guard let deepSeekClient else { return }
        Task {
            await settings.syncClient(deepSeekClient)
        }
    }

    private func saveAndTestDeepSeekConnection() async {
        persistKeysIfModified()
        let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            deepSeekTestState = .failure("请先输入 DeepSeek 备选密钥")
            return
        }

        isTestingDeepSeek = true
        deepSeekTestState = .idle
        defer { isTestingDeepSeek = false }

        let client = settings.makeDeepSeekFallbackClient()
        await client.updateAPIKey(trimmed)

        let start = Date()
        do {
            let ok = try await client.testConnection()
            let elapsedMs = max(1, Int((Date().timeIntervalSince(start) * 1000.0).rounded()))
            if ok {
                deepSeekTestState = .success(latencyMs: elapsedMs)
                onSettingsChanged?()
            } else {
                deepSeekTestState = .failure("连接未返回预期结果，请检查接口地址")
            }
        } catch {
            deepSeekTestState = .failure(error.localizedDescription)
        }
    }
}

// MARK: - Subpage: Endpoint, Thinking, ProRAW & Hardware Capability Inspector

@MainActor
private struct AdvancedSettingsSubpage: View {
    @ObservedObject var settings: AppSettings
    let capabilities: CameraCapabilityProfile
    let deepSeekClient: DeepSeekClient?

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("DeepSeek 自定义 Base URL")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("https://api.deepseek.com", text: $settings.baseURLString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.callout, design: .monospaced))
                        .onChange(of: settings.baseURLString) { _, _ in
                            syncActiveClientAsync()
                        }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("DeepSeek 模型名称")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("deepseek-flash", text: $settings.modelName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.callout, design: .monospaced))
                        .onChange(of: settings.modelName) { _, _ in
                            syncActiveClientAsync()
                        }
                }

                Toggle("暗房启用深度思考 (Thinking)", isOn: $settings.enableDarkroomThinking)

                if settings.enableDarkroomThinking {
                    Picker("思考推理深度", selection: $settings.darkroomReasoningEffort) {
                        Text("Low（推荐）").tag(DeepSeekThinkingConfig.ReasoningEffort.low)
                        Text("Medium").tag(DeepSeekThinkingConfig.ReasoningEffort.medium)
                        Text("High").tag(DeepSeekThinkingConfig.ReasoningEffort.high)
                    }
                    .onChange(of: settings.darkroomReasoningEffort) { _, _ in
                        syncActiveClientAsync()
                    }
                }

                Button("恢复默认 DeepSeek 配置") {
                    settings.resetAPIEndpointDefaults()
                    syncActiveClientAsync()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } header: {
                Text("备选接口与推理参数")
            }

            Section {
                Toggle(
                    capabilities.supportsProRAW ? "优先拍摄 Apple ProRAW (DNG)" : "优先拍摄 RAW (DNG)",
                    isOn: $settings.preferProRAW
                )
            } header: {
                Text("专业原片格式")
            } footer: {
                Text("RAW / ProRAW 保留更高后期宽容度，但单张占用 25–60 MB 空间；日常拍摄建议关闭。")
            }

            Section("当前设备镜头能力探测") {
                inspectorRow(label: "探测镜头", value: capabilities.deviceClass)
                inspectorRow(
                    label: "可用焦段",
                    value: capabilities.availableZoomFactors.map { zoomLabel($0) }.joined(separator: " / ")
                )
                inspectorRow(
                    label: "光圈能力",
                    value: capabilities.supportsVariableAperture
                        ? "实体可变光圈 (\(capabilities.supportedApertureStops.map { formatStop($0) }.joined(separator: ", ")))"
                        : "固定 \(formatStop(capabilities.fixedAperture))（浅景深自动虚化）"
                )
                inspectorRow(label: "ISO 范围", value: "\(Int(capabilities.minISO)) – \(Int(capabilities.maxISO))")
                inspectorRow(label: "快门范围", value: "\(formatShutter(capabilities.minShutterSeconds)) – \(formatShutter(capabilities.maxShutterSeconds))")
                inspectorRow(label: "Apple ProRAW", value: capabilities.supportsProRAW ? "支持" : "不支持")
                inspectorRow(label: "光学防抖 (OIS)", value: capabilities.hasOpticalImageStabilization ? "已启用" : "无")
            }
        }
        .navigationTitle("接口与镜头探测")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func syncActiveClientAsync() {
        guard let deepSeekClient else { return }
        Task {
            await settings.syncClient(deepSeekClient)
        }
    }

    private func inspectorRow(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.monospacedDigit())
        }
        .padding(.vertical, 2)
    }

    private func zoomLabel(_ factor: Double) -> String {
        if abs(factor.rounded() - factor) < 0.05 {
            return "\(Int(factor.rounded()))x"
        }
        return String(format: "%.1fx", factor)
    }

    private func formatStop(_ f: Float) -> String {
        if abs(f - 1.48) < 0.02 { return "ƒ/1.48" }
        return String(format: "ƒ/%.1f", f)
    }

    private func formatShutter(_ seconds: Double) -> String {
        if seconds >= 0.5 { return String(format: "%.1fs", seconds) }
        let denom = max(1, Int((1.0 / max(seconds, 1e-6)).rounded()))
        return "1/\(denom)s"
    }
}
