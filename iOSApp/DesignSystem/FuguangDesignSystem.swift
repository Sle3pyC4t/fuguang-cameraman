import SwiftUI

// MARK: - V5.3 「扶光 (Fuguang)」 Luxury Optical Design System
//
// Inspired by Leica M11, Halide Mark II, and Kino:
// - Warm Champagne Brass (`#E8BE63`) reserved strictly for at most ONE solid focal CTA per screen.
// - Silky Obsidian Frosted Glass (`.ultraThinMaterial` + `0.56` obsidian tint + `0.5pt` directional
//   specular catchlight) readable over pure `#FFFFFF` LED ceilings without flat charcoal stickers.
// - Optical Jade (`#4CD48B`) reserved strictly for hairline rings, status dots, and quiet checkmarks
//   (NEVER neon-green full button fills).
// - Architectural SF Pro Display + tracked SF Mono tabular readouts (ZERO bubbly `.rounded` chrome).

public enum FuguangColor {
    /// Warm Champagne Brass `#E8BE63` (Display P3: 0.910, 0.745, 0.388).
    public static let brassGold = Color(.displayP3, red: 0.910, green: 0.745, blue: 0.388, opacity: 1.0)

    /// Vertical satin metallic brass gradient (`#F3D388` -> `#DBAE4E`).
    public static let brassSheen = LinearGradient(
        colors: [
            Color(.displayP3, red: 0.953, green: 0.827, blue: 0.533, opacity: 1.0),
            Color(.displayP3, red: 0.859, green: 0.682, blue: 0.306, opacity: 1.0)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    /// Warm optical ivory (`#F6F3EC`) for machined shutter cores & primary typography.
    public static let ivoryShutter = Color(.displayP3, red: 0.965, green: 0.953, blue: 0.925, opacity: 1.0)

    /// Archival darkroom / gallery canvas (`#08080A`).
    public static let obsidianCanvas = Color(red: 0.031, green: 0.031, blue: 0.039)

    /// Elevated museum mat / grouped surface (`#111114`).
    public static let obsidianSurface = Color(red: 0.067, green: 0.067, blue: 0.078)

    /// Secondary grouped surface (`#121215`) for refined Settings rows.
    public static let obsidianRow = Color(red: 0.071, green: 0.071, blue: 0.082)

    /// Obsidian glass veil layered over `.ultraThinMaterial` (`#0A0A0C @ 0.56`) — preserves real blur
    /// depth while guaranteeing effortless legibility against bright white ceilings.
    public static let obsidianGlassTint = Color(red: 0.039, green: 0.039, blue: 0.047).opacity(0.56)

    /// Refined desaturated optical jade (`#4CD48B`) — strictly for hairline rings, dots, and subtle checkmarks.
    public static let opticalJade = Color(.displayP3, red: 0.298, green: 0.831, blue: 0.545, opacity: 1.0)

    /// Optical amber (`#E69F45`) for gentle warnings and critic suggestions.
    public static let opticalAmber = Color(.displayP3, red: 0.902, green: 0.624, blue: 0.271, opacity: 1.0)

    /// Optical crimson (`#E85656`) for errors, mute, and countdown cancel.
    public static let opticalCrimson = Color(.displayP3, red: 0.910, green: 0.337, blue: 0.337, opacity: 1.0)

    /// Directional specular catchlight gradient simulating machined glass/metal bevels.
    public static let specularHairline = LinearGradient(
        colors: [Color.white.opacity(0.24), Color.white.opacity(0.04)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static func accentHairline(_ color: Color) -> LinearGradient {
        LinearGradient(
            colors: [color.opacity(0.82), color.opacity(0.28)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

public enum FuguangMetric {
    public static let hairline: CGFloat = 0.5
    public static let activeStroke: CGFloat = 1.0
    public static let bezelStroke: CGFloat = 2.0

    public static let cardOuter: CGFloat = 20
    public static let cardInner: CGFloat = 12
    public static let printCorner: CGFloat = 4
    public static let controlBarHeight: CGFloat = 36
}

public enum FuguangFont {
    /// Architectural optical countdown (replaces bubbly `.rounded` numerals).
    public static func countdownHero(size: CGFloat = 112) -> Font {
        .system(size: size, weight: .light, design: .default).monospacedDigit()
    }

    /// Movie-grade cinema subtitle typography (SF Pro Display, zero `.rounded`).
    public static func cinemaSubtitle(large: Bool) -> Font {
        .system(size: large ? 19 : 15, weight: .semibold, design: .default)
    }

    /// Engraved optical/EXIF/frame-index monospace readout.
    public static func opticalReadout(size: CGFloat = 11, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced).monospacedDigit()
    }

    /// Quiet tracked micro-label for HUD status and museum captions.
    public static let microLabel: Font = .system(size: 11, weight: .semibold, design: .default)
}

public enum FuguangMotion {
    /// Crisp mechanical Leica shutter detent curve.
    public static let mechanicalShutter = Animation.spring(response: 0.22, dampingFraction: 0.68)

    /// Fluid optical snap for mode & focus transitions.
    public static let opticalSnap = Animation.spring(response: 0.28, dampingFraction: 0.84)
}

// MARK: - Specular Obsidian Glass Modifiers

@MainActor
public struct FuguangGlassCapsuleModifier: ViewModifier {
    public let accent: Color?
    public let strokeWidth: CGFloat

    public init(accent: Color? = nil, strokeWidth: CGFloat = FuguangMetric.hairline) {
        self.accent = accent
        self.strokeWidth = strokeWidth
    }

    public func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(FuguangColor.obsidianGlassTint)
                }
            }
            .overlay {
                if let accent {
                    Capsule().strokeBorder(FuguangColor.accentHairline(accent), lineWidth: strokeWidth)
                } else {
                    Capsule().strokeBorder(FuguangColor.specularHairline, lineWidth: strokeWidth)
                }
            }
            .shadow(color: Color.black.opacity(0.32), radius: 8, y: 2)
    }
}

@MainActor
public struct FuguangGlassCircleModifier: ViewModifier {
    public let size: CGFloat
    public let accent: Color?
    public let strokeWidth: CGFloat

    public init(size: CGFloat = FuguangMetric.controlBarHeight, accent: Color? = nil, strokeWidth: CGFloat = FuguangMetric.hairline) {
        self.size = size
        self.accent = accent
        self.strokeWidth = strokeWidth
    }

    public func body(content: Content) -> some View {
        content
            .frame(width: size, height: size)
            .background {
                ZStack {
                    Circle().fill(.ultraThinMaterial)
                    Circle().fill(FuguangColor.obsidianGlassTint)
                }
            }
            .overlay {
                if let accent {
                    Circle().strokeBorder(FuguangColor.accentHairline(accent), lineWidth: strokeWidth)
                } else {
                    Circle().strokeBorder(FuguangColor.specularHairline, lineWidth: strokeWidth)
                }
            }
            .shadow(color: Color.black.opacity(0.32), radius: 8, y: 2)
    }
}

@MainActor
public struct FuguangGlassCardModifier: ViewModifier {
    public let cornerRadius: CGFloat
    public let accent: Color?
    public let strokeWidth: CGFloat

    public init(cornerRadius: CGFloat = 18, accent: Color? = nil, strokeWidth: CGFloat = FuguangMetric.hairline) {
        self.cornerRadius = cornerRadius
        self.accent = accent
        self.strokeWidth = strokeWidth
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(FuguangColor.obsidianGlassTint)
                }
            }
            .overlay {
                if let accent {
                    shape.strokeBorder(FuguangColor.accentHairline(accent), lineWidth: strokeWidth)
                } else {
                    shape.strokeBorder(FuguangColor.specularHairline, lineWidth: strokeWidth)
                }
            }
            .shadow(color: Color.black.opacity(0.38), radius: 12, y: 4)
    }
}

public extension View {
    @MainActor
    func fuguangGlassCapsule(accent: Color? = nil, strokeWidth: CGFloat = FuguangMetric.hairline) -> some View {
        modifier(FuguangGlassCapsuleModifier(accent: accent, strokeWidth: strokeWidth))
    }

    @MainActor
    func fuguangGlassCircle(
        size: CGFloat = FuguangMetric.controlBarHeight,
        accent: Color? = nil,
        strokeWidth: CGFloat = FuguangMetric.hairline
    ) -> some View {
        modifier(FuguangGlassCircleModifier(size: size, accent: accent, strokeWidth: strokeWidth))
    }

    @MainActor
    func fuguangGlassCard(
        cornerRadius: CGFloat = 18,
        accent: Color? = nil,
        strokeWidth: CGFloat = FuguangMetric.hairline
    ) -> some View {
        modifier(FuguangGlassCardModifier(cornerRadius: cornerRadius, accent: accent, strokeWidth: strokeWidth))
    }
}

// MARK: - Tactile Mechanical Press Button Style

public struct FuguangTactileButtonStyle: ButtonStyle {
    public let pressedScale: CGFloat

    public init(pressedScale: CGFloat = 0.96) {
        self.pressedScale = pressedScale
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(FuguangMotion.mechanicalShutter, value: configuration.isPressed)
    }
}

// MARK: - Machined Leica Double-Bezel Sculpted Shutter Orb

@MainActor
public struct FuguangSculptedShutterOrb: View {
    public enum Mode {
        case capture(isBusy: Bool)
        case resume
        case reconnect
    }

    public let diameter: CGFloat
    public let mode: Mode
    public let action: () -> Void

    public init(diameter: CGFloat = 70, mode: Mode, action: @escaping () -> Void) {
        self.diameter = diameter
        self.mode = mode
        self.action = action
    }

    public var body: some View {
        let innerSize = max(44, diameter - 12)
        Button(action: action) {
            ZStack {
                switch mode {
                case .capture(let isBusy):
                    Circle()
                        .strokeBorder(FuguangColor.brassGold.opacity(isBusy ? 0.45 : 0.92), lineWidth: FuguangMetric.bezelStroke)
                        .frame(width: diameter, height: diameter)
                        .shadow(color: FuguangColor.brassGold.opacity(0.24), radius: 8, y: 2)

                    Circle()
                        .fill(FuguangColor.ivoryShutter)
                        .frame(width: innerSize, height: innerSize)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.85), Color.black.opacity(0.18)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.75
                                )
                        )
                        .scaleEffect(isBusy ? 0.88 : 1.0)
                        .animation(FuguangMotion.mechanicalShutter, value: isBusy)

                    if isBusy {
                        ProgressView()
                            .scaleEffect(0.8)
                            .tint(FuguangColor.obsidianCanvas)
                    } else {
                        Image(systemName: "camera.aperture")
                            .font(.system(size: diameter * 0.28, weight: .semibold))
                            .foregroundStyle(FuguangColor.obsidianCanvas.opacity(0.82))
                    }

                case .resume, .reconnect:
                    let isReconnect = {
                        if case .reconnect = mode { return true }
                        return false
                    }()
                    Circle()
                        .fill(FuguangColor.obsidianSurface.opacity(0.88))
                        .frame(width: diameter, height: diameter)
                        .overlay(
                            Circle().strokeBorder(FuguangColor.brassGold, lineWidth: FuguangMetric.bezelStroke)
                        )
                        .shadow(color: Color.black.opacity(0.45), radius: 10, y: 3)

                    VStack(spacing: 2) {
                        Image(systemName: isReconnect ? "arrow.clockwise" : "play.fill")
                            .font(.system(size: diameter * 0.28, weight: .bold))
                            .foregroundStyle(FuguangColor.brassGold)
                        Text(isReconnect ? "重连" : "继续")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(FuguangColor.ivoryShutter)
                    }
                }
            }
            .frame(width: max(diameter, 64), height: max(diameter, 64))
            .contentShape(Circle())
        }
        .buttonStyle(FuguangTactileButtonStyle(pressedScale: 0.92))
    }
}
