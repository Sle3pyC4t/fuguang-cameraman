import FuguangCore
import SwiftUI

// MARK: - Isolated 20–60Hz Motion HUD Leaf (Zero Parent ViewfinderScreen Re-Evaluations!)

@MainActor
internal struct MotionGuidanceCenterLeafView: View {
    @ObservedObject var motionTracker: MotionGuidanceTracker
    let isCompactLandscape: Bool
    let hideCenterGuidance: Bool
    let activeSubjectLabel: String?
    let onDismissGuidance: (() -> Void)?

    @State private var arrowPulse: Bool = false
    @State private var alignedCenterDimmed: Bool = false
    @State private var alignFadeTask: Task<Void, Never>?

    private let emerald = Color(red: 0.28, green: 0.90, blue: 0.56)

    var body: some View {
        let state = motionTracker.alignmentState
        let isVerifying = motionTracker.isAwaitingVerification

        ZStack {
            // Subtle breathing amber frame glow while AI is verifying the aligned frame!
            if !hideCenterGuidance && isVerifying {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        Color("AccentColor").opacity(arrowPulse ? 0.85 : 0.28),
                        lineWidth: 2.2
                    )
                    .shadow(color: Color("AccentColor").opacity(arrowPulse ? 0.48 : 0.14), radius: 8)
                    .allowsHitTesting(false)
            }

            // 1. Subtle Offline Horizon Level (already EMA-smoothed — ZERO 60Hz spring transaction spam!)
            if !hideCenterGuidance && !state.hasActiveGuidance && !isVerifying && motionTracker.isWithinHorizonIndicatorRange {
                offlineHorizonLevel
                    .allowsHitTesting(false)
            }

            // 2. Active Visual Guidance Center (arrows, reticle, level, zoom, verifying, or emerald lock-in)
            if !hideCenterGuidance && ((state.hasActiveGuidance && state.visualStyle != .none) || isVerifying) {
                activeGuidanceView(state: state, isVerifying: isVerifying)
                    .padding(.bottom, isCompactLandscape ? 22 : 28)
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.72).repeatForever(autoreverses: true)) {
                arrowPulse = true
            }
        }
        .onDisappear {
            alignFadeTask?.cancel()
            alignFadeTask = nil
        }
        .onChange(of: state.isAligned, initial: true) { _, isNowAligned in
            alignFadeTask?.cancel()
            alignFadeTask = nil
            if isNowAligned {
                alignedCenterDimmed = false
                alignFadeTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.35)) {
                        alignedCenterDimmed = true
                    }
                }
            } else {
                alignedCenterDimmed = false
            }
        }
    }

    private var offlineHorizonLevel: some View {
        let levelColor: Color = motionTracker.isHorizonLevel ? emerald : .white.opacity(0.72)
        return ZStack {
            HStack(spacing: 84) {
                Capsule()
                    .fill(levelColor.opacity(0.82))
                    .frame(width: 14, height: 1.8)
                Capsule()
                    .fill(levelColor.opacity(0.82))
                    .frame(width: 14, height: 1.8)
            }

            Capsule()
                .fill(levelColor)
                .frame(width: motionTracker.isHorizonLevel ? 74 : 58, height: motionTracker.isHorizonLevel ? 2.4 : 1.8)
                .rotationEffect(.degrees(-motionTracker.horizonRollDegrees))
        }
        .shadow(color: .black.opacity(0.82), radius: 2.5)
    }

    private func activeGuidanceView(state: GuidanceAlignmentState, isVerifying: Bool) -> some View {
        VStack(spacing: isCompactLandscape ? 8 : 12) {
            guidanceVisualCenter(state: state, isVerifying: isVerifying)
                .frame(
                    width: isCompactLandscape ? 210 : 256,
                    height: isCompactLandscape ? 158 : 204
                )
                .allowsHitTesting(false)

            guidanceCuePill(state: state, isVerifying: isVerifying)
        }
    }

    @ViewBuilder
    private func guidanceVisualCenter(state: GuidanceAlignmentState, isVerifying: Bool) -> some View {
        if isVerifying {
            verifyingGuidanceView
        } else {
            switch state.visualStyle {
            case .none:
                EmptyView()
            case .reticle:
                reticleGuidanceView(state: state)
            case .levelOnly:
                activeLevelGuidanceView
            case .distance:
                distanceOrZoomGuidanceView(direction: state.liveDirection)
            case .aligned:
                alignedGuidanceView
            }
        }
    }

    private func reticleGuidanceView(state: GuidanceAlignmentState) -> some View {
        let dotTravel: CGFloat = isCompactLandscape ? 28.0 : 34.0
        let ringSize: CGFloat = isCompactLandscape ? 64.0 : 72.0
        let dotX = CGFloat(state.dotOffsetX) * dotTravel
        let dotY = CGFloat(state.dotOffsetY) * dotTravel
        let arrow = directionalArrowSpec(for: state.liveDirection)

        return ZStack {
            if !arrow.symbolName.isEmpty {
                ZStack {
                    Circle()
                        .fill(Color.black.opacity(0.74))
                        .frame(width: 52, height: 52)
                        .overlay(
                            Circle()
                                .strokeBorder(Color("AccentColor").opacity(0.88), lineWidth: 1.6)
                        )
                    Image(systemName: arrow.symbolName)
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(Color("AccentColor"))
                }
                .shadow(color: .black.opacity(0.72), radius: 8, y: 2)
                .offset(
                    x: arrow.baseOffset.width + arrow.pulseOffset.width,
                    y: arrow.baseOffset.height + arrow.pulseOffset.height
                )
            }

            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.30))
                    .frame(width: ringSize, height: ringSize)

                Circle()
                    .strokeBorder(Color.white.opacity(0.82), lineWidth: 1.6)
                    .frame(width: ringSize, height: ringSize)
                    .shadow(color: .black.opacity(0.72), radius: 3)

                Path { path in
                    let half = ringSize / 2.0
                    path.move(to: CGPoint(x: half - 6, y: half))
                    path.addLine(to: CGPoint(x: half + 6, y: half))
                    path.move(to: CGPoint(x: half, y: half - 6))
                    path.addLine(to: CGPoint(x: half, y: half + 6))
                }
                .stroke(Color.white.opacity(0.72), lineWidth: 1.1)
                .frame(width: ringSize, height: ringSize)
                .shadow(color: .black.opacity(0.72), radius: 2)

                Circle()
                    .fill(Color("AccentColor"))
                    .frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.65), radius: 4)
                    .offset(x: dotX, y: dotY)
            }
        }
    }

    private var activeLevelGuidanceView: some View {
        let isFlat = abs(motionTracker.horizonRollDegrees) <= 2.0
        let barColor: Color = isFlat ? emerald : Color("AccentColor")

        return ZStack {
            HStack(spacing: 112) {
                Capsule()
                    .fill(Color.white.opacity(0.88))
                    .frame(width: 22, height: 2.6)
                Capsule()
                    .fill(Color.white.opacity(0.88))
                    .frame(width: 22, height: 2.6)
            }
            .shadow(color: .black.opacity(0.80), radius: 3)

            Capsule()
                .fill(barColor)
                .frame(width: 96, height: 3.6)
                .shadow(color: .black.opacity(0.72), radius: 4)
                .rotationEffect(.degrees(-motionTracker.horizonRollDegrees))
        }
    }

    private func distanceOrZoomGuidanceView(direction: MoveDirection) -> some View {
        let isZoom = (direction == .zoomIn || direction == .zoomOut)
        let symbol: String = {
            switch direction {
            case .zoomIn, .closer: return "plus.magnifyingglass"
            case .zoomOut, .back: return "minus.magnifyingglass"
            default: return "plus.magnifyingglass"
            }
        }()

        return ZStack {
            Circle()
                .fill(Color.black.opacity(0.72))
                .frame(width: 76, height: 76)
            Circle()
                .strokeBorder(Color("AccentColor").opacity(0.90), lineWidth: 2.0)
                .frame(width: 76, height: 76)

            if isZoom {
                VStack(spacing: 2) {
                    Image(systemName: symbol)
                        .font(.system(size: 18, weight: .bold))
                    Text(formattedRecommendedZoom(for: direction))
                        .font(.system(size: 18, weight: .heavy, design: .rounded))
                }
                .foregroundStyle(Color("AccentColor"))
                .scaleEffect(arrowPulse ? 1.07 : 0.96)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Color("AccentColor"))
                    .scaleEffect(arrowPulse ? 1.09 : 0.95)
            }
        }
        .shadow(color: .black.opacity(0.70), radius: 8, y: 2)
    }

    private var verifyingGuidanceView: some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.62))
                .frame(width: 72, height: 72)
            Circle()
                .strokeBorder(Color("AccentColor").opacity(arrowPulse ? 0.96 : 0.45), lineWidth: 2.4)
                .frame(width: 72, height: 72)
                .scaleEffect(arrowPulse ? 1.06 : 0.97)
            ProgressView()
                .progressViewStyle(.circular)
                .tint(Color("AccentColor"))
                .scaleEffect(0.98)
        }
    }

    private var alignedGuidanceView: some View {
        ZStack {
            Circle()
                .fill(emerald.opacity(0.24))
                .frame(width: 74, height: 74)
            Circle()
                .strokeBorder(emerald, lineWidth: 3.0)
                .frame(width: 74, height: 74)
            Image(systemName: "checkmark")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(emerald)
        }
        .shadow(color: .black.opacity(0.50), radius: 8)
        .scaleEffect(alignedCenterDimmed ? 0.92 : 1.0)
        .opacity(alignedCenterDimmed ? 0.14 : 1.0)
    }

    private func guidanceCuePill(state: GuidanceAlignmentState, isVerifying: Bool) -> some View {
        let aligned = !isVerifying && (state.visualStyle == .aligned || state.isAligned)
        let rawReason = motionTracker.liveReasonShort?.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle: String? = {
            guard !isVerifying else { return nil }
            let cleanSubject = activeSubjectLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let reason = rawReason, !reason.isEmpty {
                if let subject = cleanSubject, !subject.isEmpty, !reason.contains(subject) {
                    return "拍「\(subject)」· \(reason)"
                }
                return reason
            }
            if let subject = cleanSubject, !subject.isEmpty {
                return "主角：\(subject)"
            }
            return nil
        }()

        return HStack(spacing: 8) {
            if isVerifying {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(Color("AccentColor"))
                    .scaleEffect(0.72)
            } else if aligned {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .bold))
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(isVerifying ? "AI 正在复检新画面…" : (aligned ? "拍！" : state.liveShortLabel))
                    .font(.system(size: aligned ? 17 : 15.5, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(aligned ? .black.opacity(0.75) : .white.opacity(0.84))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            if let onDismissGuidance {
                Button(action: onDismissGuidance) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(aligned ? .black.opacity(0.70) : .white.opacity(0.82))
                        .frame(width: 24, height: 24)
                        .background(
                            (aligned ? Color.black.opacity(0.14) : Color.white.opacity(0.18)),
                            in: Circle()
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭引导")
            }
        }
        .foregroundStyle(aligned ? .black : .white)
        .padding(.leading, aligned ? 15 : 14)
        .padding(.trailing, onDismissGuidance != nil ? 2 : 15)
        .padding(.vertical, onDismissGuidance != nil ? 1 : (subtitle != nil ? 7 : 8))
        .frame(maxWidth: 290)
        .background(
            aligned ? emerald : Color.black.opacity(0.82),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                aligned ? Color.white.opacity(0.45) : Color("AccentColor").opacity(0.78),
                lineWidth: 1.1
            )
        )
        .shadow(color: (aligned ? emerald : Color.black).opacity(0.50), radius: 8, y: 3)
    }

    private struct DirectionalArrowSpec {
        let symbolName: String
        let baseOffset: CGSize
        let pulseOffset: CGSize
    }

    private func directionalArrowSpec(for direction: MoveDirection) -> DirectionalArrowSpec {
        let pulse: CGFloat = arrowPulse ? 6 : -1
        let horizOffset: CGFloat = isCompactLandscape ? 66 : 82
        let vertOffset: CGFloat = isCompactLandscape ? 54 : 72
        switch direction {
        case .left:
            return DirectionalArrowSpec(
                symbolName: "arrow.left",
                baseOffset: CGSize(width: -horizOffset, height: 0),
                pulseOffset: CGSize(width: -pulse, height: 0)
            )
        case .right:
            return DirectionalArrowSpec(
                symbolName: "arrow.right",
                baseOffset: CGSize(width: horizOffset, height: 0),
                pulseOffset: CGSize(width: pulse, height: 0)
            )
        case .up, .tiltUp:
            return DirectionalArrowSpec(
                symbolName: "arrow.up",
                baseOffset: CGSize(width: 0, height: -vertOffset),
                pulseOffset: CGSize(width: 0, height: -pulse)
            )
        case .down, .tiltDown:
            return DirectionalArrowSpec(
                symbolName: "arrow.down",
                baseOffset: CGSize(width: 0, height: vertOffset),
                pulseOffset: CGSize(width: 0, height: pulse)
            )
        case .levelLeft, .levelRight, .closer, .back, .zoomIn, .zoomOut, .holdStill:
            return DirectionalArrowSpec(symbolName: "", baseOffset: .zero, pulseOffset: .zero)
        }
    }

    private func formattedRecommendedZoom(for direction: MoveDirection) -> String {
        let target = motionTracker.recommendedZoomFactor ?? (direction == .zoomIn ? 2.0 : 0.5)
        if abs(target.rounded() - target) < 0.05 {
            return "\(Int(target.rounded()))×"
        }
        return String(format: "%.1f×", target)
    }
}
