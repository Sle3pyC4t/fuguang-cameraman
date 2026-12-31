import FuguangCore
import SwiftUI

/// V2.4 Visible AI Thinking + Subject Alignment + Zero-Lag Gravity-Rotated HUD Overlay:
///
/// 1. **Zero 60Hz Parent Subscription**:
///    - Holds `motionTracker` as a plain non-observed reference and observes ONLY 0Hz-idle `DeviceOrientationModel`.
///    - All 20–60Hz motion HUD updates live strictly inside `MotionGuidanceCenterLeafView`.
/// 2. **Unmistakable AI Thinking State (Never Looks Frozen!)**:
///    - Top-center high-contrast status pill (`AI 正在看画面…` / `正在围绕「...」分析…` / `网络稍慢，AI 思考中…` + `取消`)
///      AND subtle breathing `2pt` amber glow border around the viewfinder frame while AI is analyzing or verifying!
/// 3. **Subject Lock Badge & Thumb-Friendly Disambiguation Strip**:
///    - Displays calm top badge `scope 拍：<subject> ✕` when a subject is confirmed/locked.
///    - Displays thumb-friendly bottom `想拍哪个？` candidate strip + `◎ 自己圈` button right above `[ ● AI ]`
///      whenever `pendingCandidates` is non-empty.
/// 4. **Portrait-Lock-Immune Virtual Gravity-Rotated HUD Frame**:
///    - Swaps virtual canvas dimensions (`W×H` <-> `H×W`) and rotates by `orientationModel.rotationAngleDegrees`
///      (`0° / +90° / -90°`) so every pill, arrow, reticle, horizon bar, and telemetry strip stays upright!
@MainActor
public struct DirectorHUDOverlay: View {
    public let motionTracker: MotionGuidanceTracker
    @ObservedObject public var orientationModel: DeviceOrientationModel
    public let telemetry: CameraTelemetry
    public let activeHardwarePlan: SolvedHardwarePlan?
    public let recentlyAIAdjustedFields: Set<TelemetryHighlightField>
    public let isHardwareLockedByAI: Bool
    public let isAnalyzing: Bool
    public let isSlowNetworkAnalyzing: Bool
    public let isAEAFUserLocked: Bool
    public let countdownRemaining: Int?
    public let thermalWarning: String?
    public let isProMode: Bool
    public let hideCenterGuidance: Bool
    public let activeSubjectLabel: String?
    public let hasLockedSubjectSelection: Bool
    public let pendingCandidates: [SubjectCandidate]
    public let isSubjectSelectionMode: Bool
    public let isCinemaLookActive: Bool
    public let cinemaLookCaption: String?
    public let cinemaWhisperText: String?
    public let activeOpticalIntent: OpticalIntent?
    public let onDismissGuidance: (() -> Void)?
    public let onCancelAnalyzing: (() -> Void)?
    public let onUnlockAEAF: (() -> Void)?
    public let onCancelCountdown: (() -> Void)?
    public let onClearLockedSubject: (() -> Void)?
    public let onDismissCandidates: (() -> Void)?
    public let onSelectCandidate: ((SubjectCandidate) -> Void)?
    public let onEnterLassoMode: (() -> Void)?
    public let onResetCinemaLook: (() -> Void)?
    public let onTapTelemetryBar: (() -> Void)?

    @State private var thinkingBorderPulse: Bool = false

    private let opticalJade = FuguangColor.opticalJade

    public init(
        motionTracker: MotionGuidanceTracker,
        orientationModel: DeviceOrientationModel? = nil,
        telemetry: CameraTelemetry,
        activeHardwarePlan: SolvedHardwarePlan?,
        recentlyAIAdjustedFields: Set<TelemetryHighlightField> = [],
        isHardwareLockedByAI: Bool,
        isAnalyzing: Bool,
        isSlowNetworkAnalyzing: Bool = false,
        isAEAFUserLocked: Bool = false,
        countdownRemaining: Int? = nil,
        thermalWarning: String? = nil,
        isProMode: Bool = false,
        hideCenterGuidance: Bool = false,
        activeSubjectLabel: String? = nil,
        hasLockedSubjectSelection: Bool = false,
        pendingCandidates: [SubjectCandidate] = [],
        isSubjectSelectionMode: Bool = false,
        isCinemaLookActive: Bool = false,
        cinemaLookCaption: String? = nil,
        cinemaWhisperText: String? = nil,
        activeOpticalIntent: OpticalIntent? = nil,
        onDismissGuidance: (() -> Void)? = nil,
        onCancelAnalyzing: (() -> Void)? = nil,
        onUnlockAEAF: (() -> Void)? = nil,
        onCancelCountdown: (() -> Void)? = nil,
        onClearLockedSubject: (() -> Void)? = nil,
        onDismissCandidates: (() -> Void)? = nil,
        onSelectCandidate: ((SubjectCandidate) -> Void)? = nil,
        onEnterLassoMode: (() -> Void)? = nil,
        onResetCinemaLook: (() -> Void)? = nil,
        onTapTelemetryBar: (() -> Void)? = nil
    ) {
        self.motionTracker = motionTracker
        self.orientationModel = orientationModel ?? motionTracker.orientationModel
        self.telemetry = telemetry
        self.activeHardwarePlan = activeHardwarePlan
        self.recentlyAIAdjustedFields = recentlyAIAdjustedFields
        self.isHardwareLockedByAI = isHardwareLockedByAI
        self.isAnalyzing = isAnalyzing
        self.isSlowNetworkAnalyzing = isSlowNetworkAnalyzing
        self.isAEAFUserLocked = isAEAFUserLocked
        self.countdownRemaining = countdownRemaining
        self.thermalWarning = thermalWarning
        self.isProMode = isProMode
        self.hideCenterGuidance = hideCenterGuidance
        self.activeSubjectLabel = activeSubjectLabel
        self.hasLockedSubjectSelection = hasLockedSubjectSelection
        self.pendingCandidates = pendingCandidates
        self.isSubjectSelectionMode = isSubjectSelectionMode
        self.isCinemaLookActive = isCinemaLookActive
        self.cinemaLookCaption = cinemaLookCaption
        self.cinemaWhisperText = cinemaWhisperText
        self.activeOpticalIntent = activeOpticalIntent
        self.onDismissGuidance = onDismissGuidance
        self.onCancelAnalyzing = onCancelAnalyzing
        self.onUnlockAEAF = onUnlockAEAF
        self.onCancelCountdown = onCancelCountdown
        self.onClearLockedSubject = onClearLockedSubject
        self.onDismissCandidates = onDismissCandidates
        self.onSelectCandidate = onSelectCandidate
        self.onEnterLassoMode = onEnterLassoMode
        self.onResetCinemaLook = onResetCinemaLook
        self.onTapTelemetryBar = onTapTelemetryBar
    }

    public var body: some View {
        GeometryReader { geo in
            let isRotatedLandscape = orientationModel.physicalOrientation != .portrait
            let hudWidth = isRotatedLandscape ? geo.size.height : geo.size.width
            let hudHeight = isRotatedLandscape ? geo.size.width : geo.size.height
            let suppressGuidance = hideCenterGuidance
                || isAnalyzing
                || countdownRemaining != nil
                || isSubjectSelectionMode
                || !pendingCandidates.isEmpty

            ZStack {
                // 0. Whisper-thin 1.0pt brass breathing hairline while AI is analyzing
                if isAnalyzing && !isSubjectSelectionMode {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            FuguangColor.brassGold.opacity(thinkingBorderPulse ? 0.50 : 0.15),
                            lineWidth: FuguangMetric.activeStroke
                        )
                        .allowsHitTesting(false)
                        .onAppear {
                            thinkingBorderPulse = false
                            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                                thinkingBorderPulse = true
                            }
                        }
                        .onDisappear {
                            thinkingBorderPulse = false
                        }
                }

                // 1. Isolated 20–60Hz Motion Leaf View (ONLY this leaf observes MotionGuidanceTracker!)
                MotionGuidanceCenterLeafView(
                    motionTracker: motionTracker,
                    isCompactLandscape: isRotatedLandscape,
                    hideCenterGuidance: suppressGuidance,
                    activeSubjectLabel: activeSubjectLabel,
                    onDismissGuidance: onDismissGuidance
                )

                // 2. Rotated Countdown Numeral (architectural optical display — zero .rounded!)
                if let remaining = countdownRemaining {
                    VStack(spacing: 12) {
                        Text("\(remaining)")
                            .font(FuguangFont.countdownHero(size: 86))
                            .foregroundStyle(FuguangColor.ivoryShutter)
                            .shadow(color: .black.opacity(0.75), radius: 10)
                        if let onCancelCountdown {
                            Button(action: onCancelCountdown) {
                                Text("点击取消")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(FuguangColor.ivoryShutter)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .fuguangGlassCapsule()
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(FuguangTactileButtonStyle())
                        }
                    }
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                }

                // 3. Top Status Pills & Bottom Disambiguation / Telemetry Chrome
                VStack(spacing: 8) {
                    // Top-Center Prominent AI Thinking Pill (ALWAYS unmistakable while analyzing!)
                    if isAnalyzing && !isSubjectSelectionMode && countdownRemaining == nil {
                        analyzingTopStatusPill
                            .transition(.move(edge: .top).combined(with: .opacity))
                    } else if !isSubjectSelectionMode,
                              pendingCandidates.isEmpty,
                              let displaySubject = (activeSubjectLabel?.isEmpty == false ? activeSubjectLabel : (hasLockedSubjectSelection ? "已圈选主角" : nil)) {
                        lockedSubjectTopPill(displaySubject)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if isAEAFUserLocked, let onUnlockAEAF, !isSubjectSelectionMode {
                        Button(action: onUnlockAEAF) {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.fill")
                                    .font(.caption2.weight(.bold))
                                Text("AE/AF 锁定 · 点按解锁")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color("AccentColor"), in: Capsule())
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if let thermalWarning, !thermalWarning.isEmpty, !isSubjectSelectionMode {
                        HStack(spacing: 6) {
                            Image(systemName: "thermometer.high")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                            Text(thermalWarning)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.74), in: Capsule())
                        .overlay(Capsule().strokeBorder(.orange.opacity(0.55), lineWidth: 0.7))
                        .allowsHitTesting(false)
                    }

                    Spacer(minLength: 0)

                    // V3.0.1 Zero-Clutter Bottom Slot (MAX 1 calm row above Telemetry — NEVER stack Whisper + Active Pill!)
                    let hasWhisper = !isSubjectSelectionMode
                        && pendingCandidates.isEmpty
                        && !isAnalyzing
                        && countdownRemaining == nil
                        && (cinemaWhisperText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)

                    if hasWhisper, let whisper = cinemaWhisperText {
                        cinemaWhisperPill(whisper)
                            .allowsHitTesting(false)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else if !pendingCandidates.isEmpty && !isAnalyzing && !isSubjectSelectionMode && countdownRemaining == nil {
                        // Thumb-Friendly Bottom Disambiguation Strip (when scene is ambiguous!)
                        candidateDisambiguationStrip
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if isCinemaLookActive,
                              !isSubjectSelectionMode,
                              pendingCandidates.isEmpty,
                              !isAnalyzing,
                              countdownRemaining == nil,
                              let onResetCinemaLook {
                        // Calm 1-Tap Reset Pill (`✨ 清透纪实 ✕`) shown ONLY after fleeting whisper fades
                        cinemaActiveResetRow(onReset: onResetCinemaLook)
                            .transition(.opacity)
                    }

                    if !isSubjectSelectionMode {
                        cinemaAutopilotDashboard
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .frame(width: hudWidth, height: hudHeight)
            .rotationEffect(.degrees(orientationModel.rotationAngleDegrees))
            .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
            .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
        }
    }

    // MARK: - Top AI Thinking Pill & Locked Subject Pill

    private var analyzingTopStatusPill: some View {
        let labelText: String = {
            if isSlowNetworkAnalyzing {
                return "网络稍慢，AI 思考中…"
            }
            if let subject = activeSubjectLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !subject.isEmpty {
                return "正在围绕「\(subject)」分析…"
            }
            if hasLockedSubjectSelection {
                return "正在分析圈选主角…"
            }
            return "AI 正在看画面…"
        }()

        return HStack(spacing: 8) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(Color("AccentColor"))
                .scaleEffect(0.78)

            Circle()
                .fill(Color("AccentColor"))
                .frame(width: 6, height: 6)
                .opacity(thinkingBorderPulse ? 1.0 : 0.35)

            Text(labelText)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            if let onCancelAnalyzing {
                Button(action: onCancelAnalyzing) {
                    Text("取消")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color("AccentColor"), in: Capsule())
                        .frame(minWidth: 44, minHeight: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消 AI 分析")
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, onCancelAnalyzing != nil ? 4 : 14)
        .padding(.vertical, onCancelAnalyzing != nil ? 2 : 8)
        .fuguangGlassCapsule(accent: FuguangColor.brassGold, strokeWidth: FuguangMetric.hairline)
    }

    private func lockedSubjectTopPill(_ subject: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "scope")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(FuguangColor.brassGold)
            Text("拍：\(subject)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(FuguangColor.ivoryShutter)
                .lineLimit(1)

            if let onClearLockedSubject {
                Button(action: onClearLockedSubject) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.82))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.14), in: Circle())
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(FuguangTactileButtonStyle())
                .accessibilityLabel("取消锁定主角")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, onClearLockedSubject != nil ? 2 : 12)
        .padding(.vertical, onClearLockedSubject != nil ? 1 : 6)
        .fuguangGlassCapsule(accent: FuguangColor.brassGold, strokeWidth: FuguangMetric.hairline)
    }

    // MARK: - Thumb-Friendly Bottom Disambiguation Strip

    private var candidateDisambiguationStrip: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color("AccentColor"))
                Text("想拍哪个？点画面或选一个")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Spacer(minLength: 4)
                // Always-visible 1-tap `◎ 自己圈` pinned in header (zero horizontal scrolling!)
                if let onEnterLassoMode {
                    Button(action: onEnterLassoMode) {
                        HStack(spacing: 3.5) {
                            Image(systemName: "scope")
                                .font(.system(size: 11, weight: .bold))
                            Text("自己圈")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color("AccentColor"), in: Capsule())
                        .frame(minHeight: 38)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("自己在画面上圈选主角")
                }
                if let onDismissCandidates {
                    Button(action: onDismissCandidates) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.82))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.16), in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭主角选择")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, onDismissCandidates != nil ? 2 : 10)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(pendingCandidates) { candidate in
                        Button {
                            onSelectCandidate?(candidate)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(candidate.name)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if !candidate.hint.isEmpty {
                                    Text(candidate.hint)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.72))
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .frame(minHeight: 44)
                            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color("AccentColor").opacity(0.70), lineWidth: 1.0)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
            }
        }
        .padding(.top, (onDismissCandidates != nil || onEnterLassoMode != nil) ? 2 : 9)
        .padding(.bottom, 9)
        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color("AccentColor").opacity(0.55), lineWidth: 0.9)
        )
        .shadow(color: .black.opacity(0.55), radius: 8, y: 2)
    }

    // MARK: - V3.0.1 Cinema Autopilot Whisper & Clean 1-Tap Reset Pill

    private func cinemaWhisperPill(_ whisper: String) -> some View {
        let showIntentBadge = activeOpticalIntent.map { !whisper.contains($0.displayLabel) } ?? false
        return HStack(spacing: 6) {
            Image(systemName: "film.stack")
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color("AccentColor"))
            Text(whisper)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            if showIntentBadge, let intent = activeOpticalIntent {
                Text("· \(intent.displayLabel)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color("AccentColor"))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .fuguangGlassCapsule(accent: FuguangColor.brassGold, strokeWidth: FuguangMetric.hairline)
    }

    private func cinemaActiveResetRow(onReset: @escaping () -> Void) -> some View {
        let shortTag: String = {
            if let caption = cinemaLookCaption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty {
                return caption
            }
            return "电影氛围"
        }()

        return Button(action: onReset) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(FuguangColor.brassGold)
                Text(shortTag)
                    .font(FuguangFont.microLabel)
                    .foregroundStyle(FuguangColor.ivoryShutter)
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 18, height: 18)
                    .background(Color.white.opacity(0.14), in: Circle())
            }
            .padding(.leading, 10)
            .padding(.trailing, 5)
            .padding(.vertical, 5)
            .fuguangGlassCapsule(accent: FuguangColor.brassGold, strokeWidth: FuguangMetric.hairline)
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(FuguangTactileButtonStyle())
        .accessibilityLabel("退出\(shortTag)，恢复原图")
    }

    // MARK: - Single-Line Cinema Autopilot Dashboard Telemetry Bar

    private var cinemaAutopilotDashboard: some View {
        let isGlowing = isCinemaLookActive || isHardwareLockedByAI || !recentlyAIAdjustedFields.isEmpty
        let barContent = HStack(spacing: 4) {
            HStack(spacing: 3) {
                Circle()
                    .fill(isGlowing ? FuguangColor.brassGold : opticalJade)
                    .frame(width: 5, height: 5)
                Text("AI")
                    .font(FuguangFont.opticalReadout(size: 9.5, weight: .bold))
                    .foregroundStyle(isCinemaLookActive ? FuguangColor.brassGold : FuguangColor.ivoryShutter.opacity(0.92))
                    .lineLimit(1)
            }
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(
                isCinemaLookActive ? FuguangColor.brassGold.opacity(0.16) : Color.white.opacity(0.10),
                in: Capsule()
            )

            telemetrySegment("\(telemetry.equivalentFocalLengthMM)mm", highlighted: recentlyAIAdjustedFields.contains(.zoom))
            dot
            telemetrySegment(formattedAperture, highlighted: recentlyAIAdjustedFields.contains(.aperture) || (isCinemaLookActive && activeOpticalIntent != nil))
            dot
            telemetrySegment(telemetry.formattedShutterSpeed, highlighted: recentlyAIAdjustedFields.contains(.shutter))
            dot
            telemetrySegment("ISO \(Int(telemetry.iso.rounded()))", highlighted: recentlyAIAdjustedFields.contains(.iso))
            dot
            telemetrySegment("\(Int((telemetry.kelvin / 50.0).rounded() * 50))K", highlighted: recentlyAIAdjustedFields.contains(.kelvin) || isCinemaLookActive)
            dot
            telemetrySegment(formattedEV, highlighted: recentlyAIAdjustedFields.contains(.evBias) || isCinemaLookActive)
        }
        .font(FuguangFont.opticalReadout(size: 10, weight: .medium))
        .tracking(0.3)
        .lineLimit(1)
        .minimumScaleFactor(0.70)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .fuguangGlassCapsule(
            accent: isGlowing ? FuguangColor.brassGold : nil,
            strokeWidth: isCinemaLookActive ? FuguangMetric.activeStroke : FuguangMetric.hairline
        )
        .animation(.easeInOut(duration: 0.25), value: recentlyAIAdjustedFields)
        .animation(.easeInOut(duration: 0.35), value: isCinemaLookActive)

        return Group {
            if isProMode, let onTapTelemetryBar {
                Button(action: onTapTelemetryBar) {
                    barContent
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                barContent
                    .allowsHitTesting(false)
            }
        }
    }

    private func telemetrySegment(_ text: String, highlighted: Bool) -> some View {
        Text(text)
            .lineLimit(1)
            .minimumScaleFactor(0.70)
            .foregroundStyle(highlighted ? Color("AccentColor") : .white.opacity(0.84))
            .fontWeight(highlighted ? .bold : .medium)
    }

    private var dot: some View {
        Text("·")
            .foregroundStyle(.white.opacity(0.35))
            .lineLimit(1)
    }

    private var formattedAperture: String {
        if let plan = activeHardwarePlan {
            switch plan.apertureRouting {
            case .physical(let f):
                return formatFStop(f)
            case .virtualBokeh(_, let virtualF, _):
                return formatFStop(virtualF)
            case .fixed(let f):
                return formatFStop(f)
            }
        }
        return formatFStop(telemetry.aperture)
    }

    private func formatFStop(_ fNumber: Float) -> String {
        if abs(fNumber - 1.48) < 0.02 {
            return "ƒ/1.48"
        }
        return String(format: "ƒ/%.1f", fNumber)
    }

    private var formattedEV: String {
        if abs(telemetry.evBias) < 0.05 {
            return "0.0EV"
        }
        return String(format: "%+.1fEV", telemetry.evBias)
    }
}

