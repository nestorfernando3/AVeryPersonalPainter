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

    /// Radiant AQUA • Atelier sky-cerulean aquatic fill endpoints (matches reference water tracks & glows).
    static let aquaCeruleanLight = Color(.displayP3, red: 0.580, green: 0.867, blue: 0.988, opacity: 1.0)
    static let aquaCeruleanDeep = Color(.displayP3, red: 0.208, green: 0.604, blue: 0.910, opacity: 1.0)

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

    /// Subtle sunlit studio frost wash for the full-height AQUA Atelier sidebar panel.
    static func sidebarSurfaceWash(for scheme: ColorScheme, reduceTransparency: Bool) -> LinearGradient {
        if reduceTransparency {
            let base = fallbackSurfaceWash(for: scheme, reduceTransparency: true)
            return LinearGradient(colors: [base, base], startPoint: .top, endPoint: .bottom)
        }
        if scheme == .dark {
            return LinearGradient(
                colors: [
                    Color(.displayP3, red: 0.105, green: 0.112, blue: 0.124, opacity: 0.36),
                    Color(.displayP3, red: 0.082, green: 0.086, blue: 0.095, opacity: 0.44),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color(.displayP3, red: 0.982, green: 0.986, blue: 0.992, opacity: 0.42),
                    Color(.displayP3, red: 0.955, green: 0.960, blue: 0.966, opacity: 0.30),
                    Color(.displayP3, red: 0.975, green: 0.978, blue: 0.982, opacity: 0.38),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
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

    /// Full-height luminous frosted Liquid Glass studio sidebar pinned to the right (or left)
    /// edge of the studio window, with an adaptive readability wash and a crisp 1pt vertical
    /// specular glass seam on its inner edge.
    func liquidGlassSidebarPanel(onRight: Bool) -> some View {
        modifier(LiquidGlassSidebarPanelModifier(onRight: onRight))
    }

    /// Sculptural horizontal water-glass ribbon (`OrganicLiquidRibbonShape`) with native
    /// macOS 26 `.glassEffect`, glossy upper meniscus catchlight arc, Fresnel bevel rim,
    /// and graceful macOS 14–15 material fallback.
    func liquidGlassOrganicRibbon(interactive: Bool = false) -> some View {
        modifier(LiquidGlassOrganicRibbonModifier(interactive: interactive))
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

// MARK: - AQUA • Atelier Window Bezel, Organic Ribbon, Sidebar & Crystal Toggle

/// Delicate non-hit-testing 1pt sunlit Fresnel perimeter rim framing the main studio window.
struct LiquidGlassWindowBezel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    init() {}

    private var cornerRadius: CGFloat {
        if #available(macOS 26.0, *) {
            return 16
        } else {
            return 10
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let highContrast = colorSchemeContrast == .increased

        ZStack {
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.white.opacity(highContrast ? 0.42 : 0.26),
                                Color.white.opacity(highContrast ? 0.22 : 0.11),
                                Color.white.opacity(0.045),
                                Color.white.opacity(highContrast ? 0.26 : 0.15),
                            ]
                            : [
                                Color.white.opacity(highContrast ? 0.98 : 0.94),
                                Color.white.opacity(highContrast ? 0.72 : 0.56),
                                Color.black.opacity(highContrast ? 0.14 : 0.075),
                                Color.white.opacity(highContrast ? 0.74 : 0.58),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )

            // Subtle top-edge sunlit glass glint inside the perimeter rim
            shape
                .inset(by: 1.0)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.11 : 0.42),
                            Color.clear,
                            Color.clear,
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.6
                )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Sculptural horizontal water-glass ribbon silhouette with pillowy rounded ends and
/// gentle organic undulating water-meniscus contours along its top and bottom edges.
struct OrganicLiquidRibbonShape: InsettableShape {
    private let insetAmount: CGFloat

    init() {
        self.insetAmount = 0
    }

    private init(insetAmount: CGFloat) {
        self.insetAmount = insetAmount
    }

    func inset(by amount: CGFloat) -> OrganicLiquidRibbonShape {
        OrganicLiquidRibbonShape(insetAmount: insetAmount + amount)
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard r.width > 0.5, r.height > 0.5 else {
            return Path()
        }

        // Fall back smoothly to a continuous capsule if the rect is too narrow for undulations
        if r.width <= r.height * 1.25 {
            return Capsule(style: .continuous).path(in: r)
        }

        let w = r.width
        let h = r.height
        let endR = min(h * 0.48, w * 0.20)
        let amp = min(h * 0.056, 3.1)
        let xL = r.minX + endR
        let xR = r.maxX - endR
        let span = max(xR - xL, 0.001)

        // End-cap vertical extents (pillowy rounded lobes)
        let topEndY = r.minY + amp * 0.12
        let botEndY = r.maxY - amp * 0.12
        let halfEndH = (botEndY - topEndY) * 0.5
        let kappa: CGFloat = 0.55228475

        // Top contour anchors (C1 horizontal tangents at every crest & trough)
        let t0 = CGPoint(x: xL, y: topEndY)
        let t1 = CGPoint(x: xL + span * 0.26, y: r.minY + amp * 1.22)
        let t2 = CGPoint(x: xL + span * 0.50, y: r.minY + amp * 0.16)
        let t3 = CGPoint(x: xL + span * 0.74, y: r.minY + amp * 1.18)
        let t4 = CGPoint(x: xR, y: topEndY)

        // Bottom contour anchors (harmonic subtle waist under divider zones & plump center belly)
        let b4 = CGPoint(x: xR, y: botEndY)
        let b3 = CGPoint(x: xL + span * 0.74, y: r.maxY - amp * 1.02)
        let b2 = CGPoint(x: xL + span * 0.50, y: r.maxY - amp * 0.08)
        let b1 = CGPoint(x: xL + span * 0.26, y: r.maxY - amp * 1.06)
        let b0 = CGPoint(x: xL, y: botEndY)

        func addSmoothWave(from a: CGPoint, to b: CGPoint, on path: inout Path) {
            let dx = b.x - a.x
            path.addCurve(
                to: b,
                control1: CGPoint(x: a.x + dx * 0.44, y: a.y),
                control2: CGPoint(x: b.x - dx * 0.44, y: b.y)
            )
        }

        var path = Path()
        path.move(to: t0)

        // Top undulating liquid edge (left -> right)
        addSmoothWave(from: t0, to: t1, on: &path)
        addSmoothWave(from: t1, to: t2, on: &path)
        addSmoothWave(from: t2, to: t3, on: &path)
        addSmoothWave(from: t3, to: t4, on: &path)

        // Right pillowy lobe
        let rightMid = CGPoint(x: r.maxX, y: r.midY)
        path.addCurve(
            to: rightMid,
            control1: CGPoint(x: xR + endR * kappa, y: topEndY),
            control2: CGPoint(x: r.maxX, y: r.midY - halfEndH * kappa)
        )
        path.addCurve(
            to: b4,
            control1: CGPoint(x: r.maxX, y: r.midY + halfEndH * kappa),
            control2: CGPoint(x: xR + endR * kappa, y: botEndY)
        )

        // Bottom undulating liquid edge (right -> left)
        addSmoothWave(from: b4, to: b3, on: &path)
        addSmoothWave(from: b3, to: b2, on: &path)
        addSmoothWave(from: b2, to: b1, on: &path)
        addSmoothWave(from: b1, to: b0, on: &path)

        // Left pillowy lobe
        let leftMid = CGPoint(x: r.minX, y: r.midY)
        path.addCurve(
            to: leftMid,
            control1: CGPoint(x: xL - endR * kappa, y: botEndY),
            control2: CGPoint(x: r.minX, y: r.midY + halfEndH * kappa)
        )
        path.addCurve(
            to: t0,
            control1: CGPoint(x: r.minX, y: r.midY - halfEndH * kappa),
            control2: CGPoint(x: xL - endR * kappa, y: topEndY)
        )

        path.closeSubpath()
        return path
    }
}

/// Glossy top water-meniscus catchlight arc hugging the upper contour of `OrganicLiquidRibbonShape`.
private struct OrganicRibbonMeniscusHighlight: View {
    let colorScheme: ColorScheme

    var body: some View {
        OrganicLiquidRibbonShape()
            .inset(by: 1.5)
            .fill(
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [
                            Color.white.opacity(0.24),
                            Color.white.opacity(0.06),
                            Color.clear,
                        ]
                        : [
                            Color.white.opacity(0.78),
                            Color.white.opacity(0.22),
                            Color.clear,
                        ],
                    startPoint: .top,
                    endPoint: UnitPoint(x: 0.5, y: 0.48)
                )
            )
            .mask(
                LinearGradient(
                    colors: [
                        Color.clear,
                        Color.white.opacity(0.95),
                        Color.white,
                        Color.white.opacity(0.95),
                        Color.clear,
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .allowsHitTesting(false)
    }
}

private struct LiquidGlassOrganicRibbonModifier: ViewModifier {
    let interactive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased
    }

    func body(content: Content) -> some View {
        let shape = OrganicLiquidRibbonShape()
        let bezelGradient = LinearGradient(
            colors: colorScheme == .dark
                ? [
                    Color.white.opacity(increaseContrast ? 0.54 : 0.36),
                    LiquidGlassTokens.aquaCeruleanLight.opacity(0.18),
                    Color.white.opacity(0.09),
                    Color.white.opacity(0.24),
                ]
                : [
                    Color.white.opacity(0.96),
                    Color.white.opacity(0.62),
                    Color(.displayP3, red: 0.42, green: 0.62, blue: 0.78, opacity: increaseContrast ? 0.34 : 0.20),
                    Color.white.opacity(0.78),
                ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        if #available(macOS 26.0, *) {
            let base: Glass = .regular
            let tinted: Glass = LiquidGlassTokens.darkAdaptiveGlassTint(for: colorScheme).map { base.tint($0) } ?? base
            let resolved: Glass = interactive ? tinted.interactive() : tinted

            content
                .overlay(OrganicRibbonMeniscusHighlight(colorScheme: colorScheme))
                .overlay(
                    shape
                        .strokeBorder(bezelGradient, lineWidth: increaseContrast ? 1.25 : 1.0)
                        .allowsHitTesting(false)
                )
                .glassEffect(resolved, in: shape)
                .shadow(
                    color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: 0.92),
                    radius: 18,
                    y: 7
                )
        } else {
            content
                .background(
                    ZStack {
                        if reduceTransparency {
                            shape.fill(LiquidGlassTokens.fallbackSurfaceWash(for: colorScheme, reduceTransparency: true))
                        } else {
                            shape.fill(.regularMaterial)
                            shape.fill(LiquidGlassTokens.fallbackSurfaceWash(for: colorScheme, reduceTransparency: false))
                        }
                    }
                )
                .overlay(OrganicRibbonMeniscusHighlight(colorScheme: colorScheme))
                .overlay(
                    shape
                        .strokeBorder(bezelGradient, lineWidth: increaseContrast ? 1.25 : 1.0)
                        .allowsHitTesting(false)
                )
                .shadow(
                    color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: 0.95),
                    radius: 18,
                    y: 7
                )
        }
    }
}

private struct LiquidGlassSidebarPanelModifier: ViewModifier {
    let onRight: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var innerEdgeAlignment: Alignment {
        onRight ? .leading : .trailing
    }

    private var innerSeamView: some View {
        let highContrast = colorSchemeContrast == .increased
        return HStack(spacing: 0) {
            if !onRight {
                // Soft depth bevel just inside the specular edge
                Rectangle()
                    .fill(Color.black.opacity(colorScheme == .dark ? 0.26 : 0.055))
                    .frame(width: 0.5)
            }

            LinearGradient(
                colors: colorScheme == .dark
                    ? [
                        Color.white.opacity(highContrast ? 0.42 : 0.28),
                        Color.white.opacity(highContrast ? 0.28 : 0.16),
                        Color.white.opacity(highContrast ? 0.22 : 0.11),
                        Color.white.opacity(highContrast ? 0.30 : 0.18),
                    ]
                    : [
                        Color.white.opacity(0.95),
                        Color.white.opacity(0.76),
                        Color.black.opacity(highContrast ? 0.16 : 0.08),
                        Color.white.opacity(0.68),
                    ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(width: 1.0)

            if onRight {
                Rectangle()
                    .fill(Color.black.opacity(colorScheme == .dark ? 0.26 : 0.055))
                    .frame(width: 0.5)
            }
        }
        .allowsHitTesting(false)
    }

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            let base: Glass = .regular
            let resolved: Glass = LiquidGlassTokens.darkAdaptiveGlassTint(for: colorScheme).map { base.tint($0) } ?? base

            content
                .background(
                    Rectangle()
                        .fill(LiquidGlassTokens.sidebarSurfaceWash(for: colorScheme, reduceTransparency: reduceTransparency))
                )
                .glassEffect(resolved, in: Rectangle())
                .overlay(innerSeamView, alignment: innerEdgeAlignment)
                .shadow(
                    color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: 0.72),
                    radius: 20,
                    x: onRight ? -6 : 6,
                    y: 0
                )
        } else {
            content
                .background(
                    ZStack {
                        if reduceTransparency {
                            Rectangle()
                                .fill(LiquidGlassTokens.fallbackSurfaceWash(for: colorScheme, reduceTransparency: true))
                        } else {
                            Rectangle().fill(.regularMaterial)
                            Rectangle()
                                .fill(LiquidGlassTokens.sidebarSurfaceWash(for: colorScheme, reduceTransparency: false))
                        }
                    }
                )
                .overlay(innerSeamView, alignment: innerEdgeAlignment)
                .shadow(
                    color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: 0.80),
                    radius: 20,
                    x: onRight ? -6 : 6,
                    y: 0
                )
        }
    }
}

/// Sculptural AQUA • Atelier Liquid Glass pill toggle (`34×20pt` track with floating crystal glass knob).
struct AquaGlassToggle: View {
    let title: String
    @Binding var isOn: Bool
    let help: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    init(_ title: String, isOn: Binding<Bool>, help: String = "") {
        self.title = title
        self._isOn = isOn
        self.help = help
    }

    var body: some View {
        let trackShape = Capsule(style: .continuous)
        let knobDiameter: CGFloat = 16
        let trackWidth: CGFloat = 34
        let trackHeight: CGFloat = 20
        let travelOffset: CGFloat = (trackWidth - knobDiameter - 4) * 0.5

        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            if reduceMotion {
                isOn.toggle()
            } else {
                withAnimation(LiquidGlassMotion.lensSpring) {
                    isOn.toggle()
                }
            }
        } label: {
            HStack(alignment: .center, spacing: 8) {
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)

                Spacer(minLength: 4)

                ZStack {
                    // Sculptural translucent glass capsule track
                    trackShape
                        .fill(
                            isOn
                                ? AnyShapeStyle(
                                    LinearGradient(
                                        colors: colorScheme == .dark
                                            ? [
                                                LiquidGlassTokens.aquaCeruleanLight.opacity(0.68),
                                                LiquidGlassTokens.aquaCeruleanDeep.opacity(0.92),
                                            ]
                                            : [
                                                LiquidGlassTokens.aquaCeruleanLight.opacity(0.86),
                                                LiquidGlassTokens.aquaCeruleanDeep.opacity(0.92),
                                            ],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                : AnyShapeStyle(
                                    LiquidGlassTokens.recessedTrough(
                                        for: colorScheme,
                                        reduceTransparency: reduceTransparency
                                    )
                                )
                        )
                        .overlay(
                            // Glossy upper water-meniscus sheen when ON
                            trackShape
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(isOn ? 0.42 : (colorScheme == .dark ? 0.08 : 0.25)),
                                            Color.clear,
                                        ],
                                        startPoint: .top,
                                        endPoint: .center
                                    )
                                )
                                .padding(1)
                                .allowsHitTesting(false)
                        )
                        .overlay(
                            trackShape
                                .strokeBorder(
                                    isOn
                                        ? LinearGradient(
                                            colors: [
                                                Color.white.opacity(colorScheme == .dark ? 0.42 : 0.78),
                                                LiquidGlassTokens.aquaCeruleanDeep.opacity(0.45),
                                            ],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                        : LiquidGlassTokens.recessedStroke(for: colorScheme),
                                    lineWidth: colorSchemeContrast == .increased ? 1.05 : 0.8
                                )
                                .allowsHitTesting(false)
                        )
                        .shadow(
                            color: isOn
                                ? LiquidGlassTokens.aquaCeruleanDeep.opacity(colorScheme == .dark ? 0.42 : 0.28)
                                : Color.clear,
                            radius: isOn ? 5 : 0,
                            y: 1
                        )

                    // Floating refractive crystal glass knob
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: colorScheme == .dark
                                        ? [
                                            Color.white.opacity(0.42),
                                            Color.white.opacity(0.14),
                                        ]
                                        : [
                                            Color.white.opacity(0.96),
                                            Color.white.opacity(0.58),
                                        ],
                                    center: UnitPoint(x: 0.34, y: 0.28),
                                    startRadius: 0.5,
                                    endRadius: knobDiameter * 0.65
                                )
                            )

                        // Crisp top-left crystal catchlight dot
                        Ellipse()
                            .fill(Color.white.opacity(colorScheme == .dark ? 0.72 : 0.96))
                            .frame(width: 4.5, height: 3.0)
                            .rotationEffect(.degrees(-28))
                            .offset(x: -2.4, y: -3.0)
                    }
                    .frame(width: knobDiameter, height: knobDiameter)
                    .liquidGlassLens(
                        in: Circle(),
                        tint: isOn ? LiquidGlassTokens.aquaCeruleanLight.opacity(0.24) : nil,
                        interactive: true,
                        isProminent: isOn
                    )
                    .offset(x: isOn ? travelOffset : -travelOffset)
                }
                .frame(width: trackWidth, height: trackHeight)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.985))
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "Activado" : "Desactivado")
        .accessibilityAddTraits(.isButton)
    }
}
