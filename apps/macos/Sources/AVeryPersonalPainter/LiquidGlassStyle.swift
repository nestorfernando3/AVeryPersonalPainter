import AppKit
import SwiftUI

// MARK: - Liquid Glass Design System (Native macOS 26+ GPU Refraction + macOS 14–15 Optical Fallback)

/// Optical clarity tier for Liquid Glass surfaces across AVeryPersonalPainter.
/// - `.regular`: Adaptive refractive glass with balanced legibility over bright cotton paper and dark neutral desk.
/// - `.clear`: High-clarity crystal lens for slider droplets, traveling tab lenses, and lightweight floating pills.
enum LiquidGlassTone: Sendable {
    case regular
    case clear
}

/// Transition behavior when glass surfaces enter, exit, or morph inside a `LiquidGlassContainer`.
enum LiquidGlassTransitionKind: Sendable {
    case matchedGeometry
    case materialize
    case identity
}

/// Calibrated physical spring curves inspired by Apple Fluid Interfaces and `liquidglass.onemorethink.dev`.
enum LiquidGlassMotion {
    static let pressSpring = Animation.spring(response: 0.22, dampingFraction: 0.74)
    static let lensSpring = Animation.spring(response: 0.28, dampingFraction: 0.78)
    static let morphSpring = Animation.spring(response: 0.32, dampingFraction: 0.82)
    static let sliderSwell = Animation.spring(response: 0.24, dampingFraction: 0.70)
    static let strokeDim = Animation.easeOut(duration: 0.16)
}

/// Centralized optical lighting, Fresnel bezel, and adaptive contrast tokens for both
/// *Claro piedra* (Light) and *Oscuro neutro* (Dark) studio themes.
enum LiquidGlassTokens {
    /// High-contrast optical accent foreground for active pills, badges, and links in both themes.
    /// Prevents deep system-blue-on-dark-glass muddiness in Dark Mode while staying crisp in Light Mode.
    static func accentForeground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(.displayP3, red: 0.44, green: 0.77, blue: 1.0, opacity: 1.0)
            : Color(.displayP3, red: 0.04, green: 0.42, blue: 0.88, opacity: 1.0)
    }

    /// Subtle dark-mode adaptive charcoal tint so Liquid Glass panels overlapping bright white
    /// cotton paper retain crystal refraction while guaranteeing crisp secondary-text legibility.
    static func darkAdaptiveGlassTint(for scheme: ColorScheme) -> Color? {
        scheme == .dark
            ? Color(.displayP3, red: 0.075, green: 0.075, blue: 0.082, opacity: 0.30)
            : nil
    }

    /// Crisp overhead-lit Fresnel bezel catching light along the upper rim and softening around the base.
    static func bezelRim(
        for scheme: ColorScheme,
        accent: Color? = nil,
        isSelected: Bool = false,
        highContrast: Bool = false
    ) -> LinearGradient {
        if isSelected, let accent {
            return LinearGradient(
                colors: [
                    Color.white.opacity(scheme == .dark ? 0.42 : 0.88),
                    accent.opacity(scheme == .dark ? 0.78 : 0.68),
                    accent.opacity(scheme == .dark ? 0.56 : 0.46),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }

        if highContrast {
            return LinearGradient(
                colors: [
                    Color.primary.opacity(scheme == .dark ? 0.55 : 0.34),
                    Color.primary.opacity(scheme == .dark ? 0.36 : 0.22),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }

        if scheme == .dark {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.32),
                    Color.white.opacity(0.13),
                    Color.white.opacity(0.06),
                    Color.white.opacity(0.16),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.92),
                    Color.white.opacity(0.45),
                    Color.black.opacity(0.08),
                    Color.white.opacity(0.55),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    /// Delicate top specular glass glaze for inner cards and chips sitting inside a Liquid Glass panel
    /// (avoids muddy double-blur while preserving crisp optical depth).
    static func innerCardFill(
        for scheme: ColorScheme,
        isSelected: Bool = false,
        accent: Color = .accentColor,
        reduceTransparency: Bool = false
    ) -> LinearGradient {
        if isSelected {
            let topAlpha = scheme == .dark ? 0.26 : 0.16
            let bottomAlpha = scheme == .dark ? 0.14 : 0.08
            return LinearGradient(
                colors: [
                    accent.opacity(reduceTransparency ? topAlpha + 0.10 : topAlpha),
                    accent.opacity(reduceTransparency ? bottomAlpha + 0.06 : bottomAlpha),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }

        if scheme == .dark {
            return LinearGradient(
                colors: [
                    Color.white.opacity(reduceTransparency ? 0.14 : 0.095),
                    Color.white.opacity(reduceTransparency ? 0.08 : 0.042),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.white.opacity(reduceTransparency ? 0.72 : 0.50),
                    Color.white.opacity(reduceTransparency ? 0.48 : 0.22),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    /// Recessed translucent trough for segmented controls, slider channels, and plot basins.
    static func recessedTrough(for scheme: ColorScheme, reduceTransparency: Bool = false) -> Color {
        if scheme == .dark {
            return Color.black.opacity(reduceTransparency ? 0.44 : 0.26)
        } else {
            return Color(.displayP3, red: 0.20, green: 0.19, blue: 0.17, opacity: reduceTransparency ? 0.13 : 0.068)
        }
    }

    /// Subtle inner edge stroke for recessed troughs.
    static func recessedStroke(for scheme: ColorScheme) -> LinearGradient {
        if scheme == .dark {
            return LinearGradient(
                colors: [
                    Color.black.opacity(0.45),
                    Color.white.opacity(0.14),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.black.opacity(0.11),
                    Color.white.opacity(0.68),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    /// Luminous crystal sheen layered inside refractive lenses (slider droplet thumb, traveling tab lens).
    static func lensSpecularGlaze(for scheme: ColorScheme) -> LinearGradient {
        if scheme == .dark {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.36),
                    Color.white.opacity(0.15),
                    Color.white.opacity(0.06),
                    Color.white.opacity(0.18),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.90),
                    Color.white.opacity(0.46),
                    Color.white.opacity(0.18),
                    Color.white.opacity(0.56),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    /// Ambient studio elevation shadow color calibrated per theme.
    static func shadowColor(for scheme: ColorScheme, strength: Double = 1.0) -> Color {
        Color.black.opacity((scheme == .dark ? 0.38 : 0.14) * strength)
    }

    /// Subtle solid/frosted surface wash ONLY for macOS 14–15 fallback or Reduce Transparency.
    static func fallbackSurfaceWash(for scheme: ColorScheme, reduceTransparency: Bool) -> Color {
        if reduceTransparency {
            return scheme == .dark
                ? Color(.displayP3, red: 0.165, green: 0.160, blue: 0.154, opacity: 0.96)
                : Color(.displayP3, red: 0.965, green: 0.960, blue: 0.950, opacity: 0.96)
        }
        return scheme == .dark
            ? Color(.displayP3, red: 0.145, green: 0.142, blue: 0.138, opacity: 0.34)
            : Color(.displayP3, red: 0.985, green: 0.982, blue: 0.976, opacity: 0.38)
    }
}

// MARK: - Coalescing Liquid Glass Container (macOS 26+ GPU Batching & Fluid Merging)

/// Wraps sibling Liquid Glass elements in a native `GlassEffectContainer` on macOS 26+ so adjacent
/// capsules, controls, and petals share a single GPU refraction pass and coalesce organically.
struct LiquidGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

// MARK: - Native Glass Surface Modifiers (macOS 26+ `.glassEffect` + macOS 14–15 Fallback)

private struct LiquidGlassShapeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tone: LiquidGlassTone
    let tint: Color?
    let interactive: Bool
    let shadowRadius: CGFloat
    let shadowY: CGFloat
    let strokeWidth: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased
    }

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            let base: Glass = tone == .clear ? .clear : .regular
            let effectiveTint: Color? = tint ?? (tone == .regular ? LiquidGlassTokens.darkAdaptiveGlassTint(for: colorScheme) : nil)
            let tinted: Glass = effectiveTint.map { base.tint($0) } ?? base
            let resolved: Glass = interactive ? tinted.interactive() : tinted

            content
                .overlay(
                    shape
                        .strokeBorder(
                            LiquidGlassTokens.bezelRim(
                                for: colorScheme,
                                accent: tint,
                                isSelected: tint != nil && interactive,
                                highContrast: increaseContrast
                            ),
                            lineWidth: increaseContrast ? 1.15 : strokeWidth * 0.72
                        )
                        .opacity(increaseContrast ? 0.92 : (colorScheme == .dark ? 0.58 : 0.48))
                        .allowsHitTesting(false)
                )
                .glassEffect(resolved, in: shape)
        } else {
            content
                .background(
                    ZStack {
                        if reduceTransparency {
                            shape.fill(LiquidGlassTokens.fallbackSurfaceWash(for: colorScheme, reduceTransparency: true))
                        } else {
                            shape.fill(tone == .clear ? .ultraThinMaterial : .regularMaterial)
                            shape.fill(LiquidGlassTokens.fallbackSurfaceWash(for: colorScheme, reduceTransparency: false))
                            if let tint {
                                shape.fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.14))
                            }
                        }
                    }
                )
                .overlay(
                    shape
                        .strokeBorder(
                            LiquidGlassTokens.bezelRim(
                                for: colorScheme,
                                accent: tint,
                                isSelected: tint != nil && interactive,
                                highContrast: increaseContrast
                            ),
                            lineWidth: strokeWidth
                        )
                        .allowsHitTesting(false)
                )
                .shadow(
                    color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: shadowRadius > 16 ? 1.0 : 0.78),
                    radius: shadowRadius,
                    y: shadowY
                )
        }
    }
}

/// High-clarity crystal optical lens modifier used for floating magnifying thumbs (`AtelierSlider`)
/// and traveling segmented control lenses (`LiquidGlassSegmentedControl`).
private struct LiquidGlassLensModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool
    let isProminent: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            let base: Glass = .clear
            let tinted: Glass = tint.map { base.tint($0) } ?? base
            let resolved: Glass = interactive ? tinted.interactive() : tinted

            content
                .background(
                    shape
                        .fill(LiquidGlassTokens.lensSpecularGlaze(for: colorScheme))
                        .opacity(reduceTransparency ? 0.94 : (colorScheme == .dark ? 0.76 : 0.88))
                )
                .glassEffect(resolved, in: shape)
                .overlay(
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [
                                        Color.white.opacity(isProminent ? 0.62 : 0.44),
                                        tint?.opacity(0.45) ?? Color.white.opacity(0.16),
                                        Color.white.opacity(0.24),
                                    ]
                                    : [
                                        Color.white.opacity(0.98),
                                        tint?.opacity(0.32) ?? Color.black.opacity(0.10),
                                        Color.black.opacity(0.13),
                                    ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: isProminent ? 1.05 : 0.85
                        )
                        .allowsHitTesting(false)
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? (isProminent ? 0.48 : 0.34) : (isProminent ? 0.22 : 0.14)),
                    radius: isProminent ? 7 : 4,
                    y: isProminent ? 2.5 : 1.5
                )
        } else {
            content
                .background(
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(LiquidGlassTokens.lensSpecularGlaze(for: colorScheme))
                        if let tint {
                            shape.fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.12))
                        }
                    }
                )
                .overlay(
                    shape
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.32) : Color.black.opacity(0.12),
                            lineWidth: isProminent ? 1.0 : 0.8
                        )
                        .allowsHitTesting(false)
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.38 : 0.16),
                    radius: isProminent ? 6 : 3.5,
                    y: isProminent ? 2 : 1.2
                )
        }
    }
}

/// Specular inner glass card/chip surface designed to live cleanly inside floating Liquid Glass panels,
/// native popovers, and modal sheets without muddy double-blur.
private struct LiquidGlassInnerCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    let isSelected: Bool
    let accent: Color

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(
                shape.fill(
                    LiquidGlassTokens.innerCardFill(
                        for: colorScheme,
                        isSelected: isSelected,
                        accent: accent,
                        reduceTransparency: reduceTransparency
                    )
                )
            )
            .overlay(
                shape
                    .strokeBorder(
                        LiquidGlassTokens.bezelRim(
                            for: colorScheme,
                            accent: accent,
                            isSelected: isSelected,
                            highContrast: increaseContrast
                        ),
                        lineWidth: isSelected ? 1.2 : 0.78
                    )
                    .allowsHitTesting(false)
            )
            .shadow(
                color: isSelected
                    ? accent.opacity(colorScheme == .dark ? 0.22 : 0.14)
                    : Color.black.opacity(colorScheme == .dark ? 0.16 : 0.045),
                radius: isSelected ? 6 : 2.5,
                y: isSelected ? 2 : 1
            )
    }
}

/// Recessed translucent glass well/basin for grouped trays, shortcut sections, and interactive plot frames.
private struct LiquidGlassWellModifier: ViewModifier {
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(shape.fill(LiquidGlassTokens.recessedTrough(for: colorScheme, reduceTransparency: reduceTransparency)))
            .overlay(
                shape
                    .strokeBorder(LiquidGlassTokens.recessedStroke(for: colorScheme), lineWidth: 0.78)
                    .allowsHitTesting(false)
            )
    }
}

/// Tactile interactive button style providing immediate pointer-down liquid compression & spring release.
struct LiquidGlassPressButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.965
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
            .brightness(configuration.isPressed ? 0.035 : 0.0)
            .animation(reduceMotion ? .easeOut(duration: 0.10) : LiquidGlassMotion.pressSpring, value: configuration.isPressed)
    }
}

// MARK: - View Extension Convenience API

extension View {
    /// Floating Liquid Glass panel (Studio Rail, Physical Palette, Brush Gallery, Reference bars).
    func liquidGlassPanel(
        cornerRadius: CGFloat = 22,
        tone: LiquidGlassTone = .regular,
        tint: Color? = nil,
        interactive: Bool = false,
        shadowRadius: CGFloat = 24,
        shadowY: CGFloat = 10
    ) -> some View {
        modifier(
            LiquidGlassShapeModifier(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                tone: tone,
                tint: tint,
                interactive: interactive,
                shadowRadius: shadowRadius,
                shadowY: shadowY,
                strokeWidth: 0.85
            )
        )
    }

    /// Floating Liquid Glass capsule (Top Bar clusters, HUD pills, toasts, recovery banner, mode hints).
    func liquidGlassCapsule(
        tone: LiquidGlassTone = .regular,
        tint: Color? = nil,
        interactive: Bool = false,
        shadowRadius: CGFloat = 14,
        shadowY: CGFloat = 5
    ) -> some View {
        modifier(
            LiquidGlassShapeModifier(
                shape: Capsule(style: .continuous),
                tone: tone,
                tint: tint,
                interactive: interactive,
                shadowRadius: shadowRadius,
                shadowY: shadowY,
                strokeWidth: 0.8
            )
        )
    }

    /// Floating Liquid Glass circle (Radial Menu hub, floating circular controls).
    func liquidGlassCircle(
        tone: LiquidGlassTone = .regular,
        tint: Color? = nil,
        interactive: Bool = false,
        shadowRadius: CGFloat = 12,
        shadowY: CGFloat = 4
    ) -> some View {
        modifier(
            LiquidGlassShapeModifier(
                shape: Circle(),
                tone: tone,
                tint: tint,
                interactive: interactive,
                shadowRadius: shadowRadius,
                shadowY: shadowY,
                strokeWidth: 0.8
            )
        )
    }

    /// Refractive crystal optical lens (slider droplet thumb, traveling segmented tab lens).
    func liquidGlassLens<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false,
        isProminent: Bool = false
    ) -> some View {
        modifier(
            LiquidGlassLensModifier(
                shape: shape,
                tint: tint,
                interactive: interactive,
                isProminent: isProminent
            )
        )
    }

    /// Specular inner glass card/chip sitting inside a floating Liquid Glass panel, popover, or sheet.
    func liquidGlassCard(
        cornerRadius: CGFloat = 13,
        isSelected: Bool = false,
        accent: Color = .accentColor
    ) -> some View {
        modifier(
            LiquidGlassInnerCardModifier(
                cornerRadius: cornerRadius,
                isSelected: isSelected,
                accent: accent
            )
        )
    }

    /// Recessed translucent glass trough/well for secondary trays and plot frames.
    func liquidGlassWell(cornerRadius: CGFloat = 12) -> some View {
        modifier(LiquidGlassWellModifier(cornerRadius: cornerRadius))
    }

    /// Coalescing identity & morphing transition inside `LiquidGlassContainer` (macOS 26+).
    @ViewBuilder
    func liquidGlassID<ID: Hashable & Sendable>(
        _ id: ID,
        in namespace: Namespace.ID,
        transition: LiquidGlassTransitionKind = .matchedGeometry
    ) -> some View {
        if #available(macOS 26.0, *) {
            let resolvedTransition: GlassEffectTransition = switch transition {
            case .matchedGeometry: .matchedGeometry
            case .materialize: .materialize
            case .identity: .identity
            }
            self
                .glassEffectID(id, in: namespace)
                .glassEffectTransition(resolvedTransition)
        } else {
            self
        }
    }

    /// Unites related glass views into a single coalescing droplet body inside `LiquidGlassContainer` (macOS 26+).
    @ViewBuilder
    func liquidGlassUnion<ID: Hashable & Sendable>(
        id: ID,
        namespace: Namespace.ID
    ) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffectUnion(id: id, namespace: namespace)
        } else {
            self
        }
    }

    /// Native macOS 26 `.glass` / `.glassProminent` button styling with crisp fallback on macOS 14–15.
    @ViewBuilder
    func liquidGlassNativeButton(prominent: Bool = false, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                if let tint {
                    self.buttonStyle(.glassProminent).tint(tint)
                } else {
                    self.buttonStyle(.glassProminent)
                }
            } else {
                if let tint {
                    self.buttonStyle(.glass).tint(tint)
                } else {
                    self.buttonStyle(.glass)
                }
            }
        } else {
            if prominent {
                if let tint {
                    self.buttonStyle(.borderedProminent).tint(tint)
                } else {
                    self.buttonStyle(.borderedProminent)
                }
            } else {
                if let tint {
                    self.buttonStyle(.bordered).tint(tint)
                } else {
                    self.buttonStyle(.bordered)
                }
            }
        }
    }

    /// Applies transparent Liquid Glass backdrop integration to popovers and sheets on macOS 26+
    /// while preserving clean material readability on macOS 14–15.
    @ViewBuilder
    func liquidGlassPopoverSurface() -> some View {
        if #available(macOS 26.0, *) {
            self.presentationBackground(.clear)
        } else {
            self
        }
    }
}

// MARK: - Reusable Luminous Hairline Divider

struct LiquidGlassDivider: View {
    enum Axis {
        case horizontal
        case vertical(height: CGFloat? = nil)
    }

    let axis: Axis
    @Environment(\.colorScheme) private var colorScheme

    init(_ axis: Axis = .horizontal) {
        self.axis = axis
    }

    var body: some View {
        let edgeColor = colorScheme == .dark
            ? Color.white.opacity(0.16)
            : Color.black.opacity(0.10)

        switch axis {
        case .horizontal:
            LinearGradient(
                colors: [
                    edgeColor.opacity(0.08),
                    edgeColor,
                    edgeColor,
                    edgeColor.opacity(0.08),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 0.75)

        case .vertical(let height):
            LinearGradient(
                colors: [
                    edgeColor.opacity(0.10),
                    edgeColor,
                    edgeColor.opacity(0.10),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(width: 0.75, height: height)
        }
    }
}

// MARK: - Reusable Specular Keycap Pill (`P`, `B`, `W`, `D`, `⌘Z`)

struct LiquidGlassKeycap: View {
    let text: String
    var isActive: Bool = false
    var accent: Color = .accentColor

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(isActive ? accent : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        isActive
                            ? accent.opacity(colorScheme == .dark ? 0.24 : 0.16)
                            : (colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055))
                    )
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        isActive
                            ? accent.opacity(0.48)
                            : (colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.75)),
                        lineWidth: 0.65
                    )
            )
    }
}

// MARK: - Traveling Optical Lens Segmented Control (Inspired by `liquidglass.onemorethink.dev` Tabs)

/// Segmented control whose active selection glides smoothly as a crystal refractive glass lens
/// across a recessed translucent trough (`matchedGeometryEffect` + native `.glassEffect(.clear)`).
struct LiquidGlassSegmentedControl<Option: Identifiable & Hashable, Label: View>: View {
    let options: [Option]
    @Binding var selection: Option
    var cornerRadius: CGFloat = 10
    var padding: CGFloat = 3
    var spacing: CGFloat = 3
    var accentForOption: ((Option) -> Color?)? = nil
    var helpForOption: ((Option) -> String)? = nil
    @ViewBuilder let label: (Option, Bool) -> Label

    @Namespace private var lensNamespace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let outerShape = RoundedRectangle(cornerRadius: cornerRadius + padding, style: .continuous)
        let innerShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        HStack(spacing: spacing) {
            ForEach(options) { option in
                let isSelected = selection == option
                let accent = accentForOption?(option)

                Button {
                    guard selection != option else { return }
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    if reduceMotion {
                        selection = option
                    } else {
                        withAnimation(LiquidGlassMotion.lensSpring) {
                            selection = option
                        }
                    }
                } label: {
                    label(option, isSelected)
                        .frame(maxWidth: .infinity)
                        .contentShape(innerShape)
                        .background {
                            if isSelected {
                                innerShape
                                    .fill(Color.clear)
                                    .liquidGlassLens(
                                        in: innerShape,
                                        tint: accent?.opacity(colorScheme == .dark ? 0.24 : 0.14),
                                        interactive: false,
                                        isProminent: false
                                    )
                                    .matchedGeometryEffect(id: "liquidGlassActiveLens", in: lensNamespace)
                            }
                        }
                }
                .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.975))
                .help(helpForOption?(option) ?? "")
            }
        }
        .padding(padding)
        .background(
            outerShape.fill(
                LiquidGlassTokens.recessedTrough(for: colorScheme, reduceTransparency: reduceTransparency)
            )
        )
        .overlay(
            outerShape
                .strokeBorder(LiquidGlassTokens.recessedStroke(for: colorScheme), lineWidth: 0.78)
                .allowsHitTesting(false)
        )
    }
}
