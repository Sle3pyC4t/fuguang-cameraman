@preconcurrency import CoreImage
import ImageIO
import FuguangCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

extension DarkroomScreen {

    // MARK: - Custom 3-Tab Architectural Rail (Animated 1.5pt Brass Underline)

    internal var tabSelectorBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(BottomTab.allCases) { tab in
                    let isSelected = (selectedTab == tab)
                    Button {
                        FuguangHapticsEngine.shared.playFilmRollDetent()
                        withAnimation(FuguangMotion.opticalSnap) {
                            selectedTab = tab
                        }
                    } label: {
                        VStack(spacing: 7) {
                            Text(tab.rawValue)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                .tracking(0.4)
                                .foregroundStyle(isSelected ? FuguangColor.brassGold : Color.white.opacity(0.54))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)

                            ZStack {
                                Rectangle()
                                    .fill(Color.clear)
                                    .frame(height: 1.5)
                                if isSelected {
                                    Capsule()
                                        .fill(FuguangColor.brassGold)
                                        .frame(width: 28, height: 1.5)
                                        .matchedGeometryEffect(id: "darkroomActiveTab", in: darkroomTabNamespace)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(FuguangTactileButtonStyle())
                }
            }
            .padding(.horizontal, 10)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: FuguangMetric.hairline)
        }
        .background(FuguangColor.obsidianSurface)
    }

    // MARK: - Tab 1: 滤镜 (V3.0 Hero `✦ 一拍三境` + 1-Tap Film Rolls + Intensity)

    internal var filtersTabPanel: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 12) {
                // V5.3 Obsidian-Brass Signature Card: `一拍三境` (no duplicate ✦ glyph!) + `说句话修` / `原图`
                HStack(spacing: 8) {
                    Button {
                        if let cached = viewModel.contactSheetResult, !cached.variants.isEmpty, viewModel.contactSheetImages.count == cached.variants.count {
                            showMasterContactSheet = true
                        } else {
                            Task { await generateAndPresentMasterContactSheet() }
                        }
                    } label: {
                        HStack(spacing: 9) {
                            if viewModel.isGeneratingContactSheet {
                                ProgressView()
                                    .scaleEffect(0.8)
                                    .tint(FuguangColor.brassGold)
                            } else {
                                Image(systemName: "sparkles.rectangle.stack.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(FuguangColor.brassGold)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text("一拍三境")
                                    .font(.subheadline.weight(.semibold))
                                    .tracking(0.4)
                                    .foregroundStyle(FuguangColor.ivoryShutter)
                                Text(viewModel.contactSheetResult != nil ? "查看 3 张大师印相灯箱" : "洗出 3 张大师成片")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(FuguangColor.brassGold.opacity(0.82))
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(FuguangColor.brassGold.opacity(0.75))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .padding(.horizontal, 13)
                        .background(
                            ZStack {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Color(red: 0.078, green: 0.078, blue: 0.094))
                                RadialGradient(
                                    colors: [FuguangColor.brassGold.opacity(0.14), Color.clear],
                                    center: .leading,
                                    startRadius: 4,
                                    endRadius: 130
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(FuguangColor.accentHairline(FuguangColor.brassGold), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(FuguangTactileButtonStyle())
                    .disabled(viewModel.isGeneratingContactSheet || viewModel.isGeneratingAI)

                    Button {
                        withAnimation(.snappy) {
                            showAIChatComposer = true
                            selectedTab = .aiEdit
                        }
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "wand.and.stars")
                                .font(.caption.weight(.bold))
                            Text("说句话修")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.white.opacity(0.90))
                        .frame(width: 58, height: 46)
                        .background(Color.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开对话与语音修图")

                    if !viewModel.activeRecipe.isIdentity {
                        Button {
                            viewModel.recipeHistory.append(viewModel.activeRecipe)
                            viewModel.redoHistory.removeAll()
                            viewModel.activeRecipe = .identity
                            viewModel.selectedPresetID = UserPresetDTO.originalPresetID
                            viewModel.selectedPresetBaseRecipe = nil
                            viewModel.filterStrength = 1.0
                            persistProjectSnapshot()
                        } label: {
                            Text("原图")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.88))
                                .frame(minWidth: 44, minHeight: 46)
                                .padding(.horizontal, 8)
                                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)

                // Filter intensity slider with Undo snapshot recording on drag begin/end
                if let base = viewModel.selectedPresetBaseRecipe, !base.isIdentity {
                    HStack(spacing: 10) {
                        Text("滤镜浓淡")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.75))
                        Slider(value: $viewModel.filterStrength, in: 0.0...1.0) { editing in
                            if editing {
                                if viewModel.preFilterStrengthSnapshot == nil {
                                    viewModel.preFilterStrengthSnapshot = viewModel.activeRecipe
                                }
                            } else {
                                if let snapshot = viewModel.preFilterStrengthSnapshot, snapshot != viewModel.activeRecipe {
                                    viewModel.recipeHistory.append(snapshot)
                                    viewModel.redoHistory.removeAll()
                                }
                                viewModel.preFilterStrengthSnapshot = nil
                                persistProjectSnapshot()
                            }
                        }
                        .tint(Color("AccentColor"))
                        .onChange(of: viewModel.filterStrength) { _, newValue in
                            viewModel.activeRecipe = base.interpolated(strength: newValue)
                        }
                        Text("\(Int((viewModel.filterStrength * 100).rounded()))%")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(Color("AccentColor"))
                            .frame(width: 38, alignment: .trailing)
                    }
                    .padding(.horizontal, 14)
                }

                // Swipeable real-photo filter thumbnails (swatch shown only while rendering <120ms)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(persistenceStore.presets) { preset in
                            let isSelected = viewModel.selectedPresetID == preset.id
                                || (viewModel.selectedPresetID == nil && preset.recipe.isIdentity && viewModel.activeRecipe.isIdentity)

                            Button {
                                applyDarkroomPreset(preset)
                            } label: {
                                VStack(spacing: 6) {
                                    ZStack {
                                        if let thumb = viewModel.presetThumbnails[preset.id] {
                                            Image(uiImage: thumb)
                                                .resizable()
                                                .scaledToFill()
                                        } else {
                                            PresetColorSignatureSwatch(recipe: preset.recipe, filmDNA: preset.filmDNA)
                                            if preset.recipe.isIdentity {
                                                Image(systemName: "circle.slash")
                                                    .font(.callout.weight(.semibold))
                                                    .foregroundStyle(.white.opacity(0.8))
                                            }
                                        }
                                        if let dna = preset.filmDNA {
                                            VStack {
                                                Spacer()
                                                FilmDNASwatchDotsView(swatches: dna.swatches, dotSize: 5.5)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 2.5)
                                                    .background(.black.opacity(0.68), in: Capsule())
                                                    .padding(.bottom, 4)
                                            }
                                        }
                                    }
                                    .frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(isSelected ? Color("AccentColor") : .white.opacity(0.18), lineWidth: isSelected ? 2.4 : 0.8)
                                    )

                                    Text(preset.name)
                                        .font(.caption2.weight(isSelected ? .bold : .medium))
                                        .foregroundStyle(isSelected ? Color("AccentColor") : .white.opacity(0.88))
                                        .lineLimit(1)
                                }
                                .frame(width: 68)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                }
            }
            .padding(.bottom, 10)
        }
        .background(Color(white: 0.08))
    }

    // MARK: - Tab 2: AI 修图 (V3.0 Master Contact Sheet Hero + Optional Compact Chat/Voice Refinement)

    internal var aiDarkroomPanel: some View {
        let shouldShowComposer = showAIChatComposer || !viewModel.chatHistory.isEmpty
        return VStack(spacing: 0) {
            if !shouldShowComposer {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 12) {
                        Button {
                            if let cached = viewModel.contactSheetResult, !cached.variants.isEmpty, viewModel.contactSheetImages.count == cached.variants.count {
                                showMasterContactSheet = true
                            } else {
                                Task { await generateAndPresentMasterContactSheet() }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(FuguangColor.brassGold.opacity(0.14))
                                        .frame(width: 44, height: 44)
                                    if viewModel.isGeneratingContactSheet {
                                        ProgressView().tint(FuguangColor.brassGold)
                                    } else {
                                        Image(systemName: "sparkles.rectangle.stack.fill")
                                            .font(.title3.weight(.semibold))
                                            .foregroundStyle(FuguangColor.brassGold)
                                    }
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("一拍三境 · 洗出 3 张大师成片")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(FuguangColor.ivoryShutter)
                                    Text("自动给出 3 种截然不同的电影构图与胶片味道，一眼挑中绝片")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.white.opacity(0.68))
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .background(
                                ZStack {
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(Color(red: 0.078, green: 0.078, blue: 0.094))
                                    RadialGradient(
                                        colors: [FuguangColor.brassGold.opacity(0.14), Color.clear],
                                        center: .leading,
                                        startRadius: 6,
                                        endRadius: 160
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(FuguangColor.accentHairline(FuguangColor.brassGold), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(FuguangTactileButtonStyle())
                        .disabled(viewModel.isGeneratingContactSheet || viewModel.isGeneratingAI)

                        // Quick edit capsules + compact `微调` composer toggle
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(contextAwareCapsules, id: \.title) { capsule in
                                    Button {
                                        showAIChatComposer = true
                                        Task { await submitNaturalLanguageInstruction(capsule.prompt) }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: capsule.icon)
                                                .font(.caption2)
                                            Text(capsule.title)
                                                .font(.caption.weight(.medium))
                                        }
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 8)
                                        .background(Color.white.opacity(0.10), in: Capsule())
                                        .overlay(
                                            Capsule().strokeBorder(Color("AccentColor").opacity(0.38), lineWidth: 0.7)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(viewModel.isGeneratingAI || viewModel.isGeneratingContactSheet)
                                }

                                Button {
                                    withAnimation(.snappy) {
                                        showAIChatComposer = true
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "text.bubble")
                                            .font(.caption2)
                                        Text("自定义微调")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .foregroundStyle(Color("AccentColor"))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 8)
                                    .background(Color("AccentColor").opacity(0.16), in: Capsule())
                                    .overlay(
                                        Capsule().strokeBorder(Color("AccentColor").opacity(0.50), lineWidth: 0.7)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            } else {
                // Header bar with quick `✦ 一拍三境` + 3 plain-Chinese quick edit capsules
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button {
                            Task { await generateAndPresentMasterContactSheet() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "sparkles.rectangle.stack.fill")
                                    .font(.caption2.weight(.bold))
                                Text("一拍三境")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Color("AccentColor"), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.isGeneratingContactSheet || viewModel.isGeneratingAI)

                        ForEach(contextAwareCapsules, id: \.title) { capsule in
                            Button {
                                Task { await submitNaturalLanguageInstruction(capsule.prompt) }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: capsule.icon)
                                        .font(.caption2)
                                    Text(capsule.title)
                                        .font(.caption.weight(.medium))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(Color.white.opacity(0.10), in: Capsule())
                                .overlay(
                                    Capsule().strokeBorder(Color("AccentColor").opacity(0.38), lineWidth: 0.7)
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(viewModel.isGeneratingAI || viewModel.isGeneratingContactSheet)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if viewModel.chatHistory.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("自由微调这张成片")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.9))
                                    Text("点一下「一拍三境」直接出 3 张大师样片，或语音/文字说「再亮一点、裁成 16:9」。")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                            } else {
                                ForEach(viewModel.chatHistory) { turn in
                                    chatBubble(turn)
                                        .id(turn.id)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                    }
                    .onChange(of: viewModel.chatHistory.count) { _, _ in
                        if let lastID = viewModel.chatHistory.last?.id {
                            withAnimation {
                                proxy.scrollTo(lastID, anchor: .bottom)
                            }
                        }
                    }
                }

                HStack(spacing: 6) {
                    Button {
                        toggleVoiceRefinement()
                    } label: {
                        Image(systemName: speechRecognizer.isListening ? "waveform.circle.fill" : "mic.circle.fill")
                            .font(.title2)
                            .foregroundStyle(speechRecognizer.isListening ? Color("AccentColor") : .white.opacity(0.85))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isGeneratingAI || viewModel.isGeneratingContactSheet)
                    .accessibilityLabel("语音修图")

                    TextField("比如：再亮一点、温柔日落感", text: $promptInput)
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.10), in: Capsule())
                        .submitLabel(.send)
                        .onSubmit {
                            let text = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !text.isEmpty else { return }
                            promptInput = ""
                            Task { await submitNaturalLanguageInstruction(text) }
                        }

                    Button {
                        let text = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { return }
                        promptInput = ""
                        Task { await submitNaturalLanguageInstruction(text) }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .foregroundStyle(promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .gray : Color("AccentColor"))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isGeneratingAI || viewModel.isGeneratingContactSheet || promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("发送修图指令")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(white: 0.06))
            }
        }
        .background(Color(white: 0.08))
    }

    internal func chatBubble(_ turn: ChatTurnDTO) -> some View {
        let isUser = turn.role == .user
        return HStack {
            if isUser { Spacer(minLength: 36) }
            VStack(alignment: .leading, spacing: 3) {
                Text(turn.text)
                    .font(.caption)
                    .foregroundStyle(isUser ? .black : .white)
                if let recipe = turn.resultingRecipe, !recipe.styleName.isEmpty {
                    Text("已套用：\(recipe.styleName)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color("AccentColor"))
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(
                isUser ? Color("AccentColor") : Color.white.opacity(0.10),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            if !isUser { Spacer(minLength: 36) }
        }
    }

    // MARK: - Context-Aware Plain-Chinese Quick Capsules

    private struct QuickCapsule {
        let title: String
        let icon: String
        let prompt: String
    }

    private var contextAwareCapsules: [QuickCapsule] {
        var capsules: [QuickCapsule] = []
        if let telemetry = input.telemetry {
            if telemetry.highlightClipPct >= 4.0 {
                capsules.append(QuickCapsule(
                    title: "画面更通透",
                    icon: "sun.min",
                    prompt: "把刺眼亮部调柔和一点，暗部自然提亮，整体通透耐看"
                ))
            } else if telemetry.meanLuma < 0.30 {
                capsules.append(QuickCapsule(
                    title: "夜景电影感",
                    icon: "moon.stars",
                    prompt: "做成高级夜景电影色调，灯光带微柔和光晕，画面干净有层次"
                ))
            } else if telemetry.kelvin >= 5900 {
                capsules.append(QuickCapsule(
                    title: "温柔日落感",
                    icon: "sunset",
                    prompt: "做成温柔暖金日落胶片氛围，光影柔和温暖"
                ))
            }
        }

        if !(viewModel.resolvedMasks?.isEmpty ?? true) {
            capsules.append(QuickCapsule(
                title: "人像更立体",
                icon: "person.crop.rectangle",
                prompt: "让人物肤色更清透自然，背景微微虚化并压暗一点突出人物"
            ))
        }

        let fallbacks: [QuickCapsule] = [
            QuickCapsule(
                title: "复古胶片感",
                icon: "film",
                prompt: "调成耐看的复古日系胶片感，柔和颗粒，色彩自然不夸张"
            ),
            QuickCapsule(
                title: "电影宽屏裁剪",
                icon: "aspectratio",
                prompt: "帮我拉直画面并裁成 16:9 电影宽屏比例，色彩自然通透"
            ),
            QuickCapsule(
                title: "高级黑白",
                icon: "circle.lefthalf.filled",
                prompt: "调成高级黑白纪实风格，光影立体有胶片质感"
            )
        ]

        for item in fallbacks where capsules.count < 3 {
            if !capsules.contains(where: { $0.title == item.title }) {
                capsules.append(item)
            }
        }
        return Array(capsules.prefix(3))
    }

}
