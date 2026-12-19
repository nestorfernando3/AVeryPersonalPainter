import AVeryPersonalPainterCore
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

/// Calibrated physical spring curves inspired by Apple *Designing Fluid Interfaces* (WWDC 2018 / 2026).
enum LiquidGlassMotion {
    /// Snappy tactile press compression & release.
    static let pressSpring = Animation.spring(response: 0.18, dampingFraction: 0.80)
    /// Smooth critically-damped traveling glass lens & toggle glide.
    static let lensSpring = Animation.spring(response: 0.26, dampingFraction: 0.86)
    /// Graceful zero-jank panel & sidebar morph.
    static let morphSpring = Animation.spring(response: 0.30, dampingFraction: 0.88)
    /// Crisp physical water-droplet swell on pointer-down.
    static let sliderSwell = Animation.spring(response: 0.22, dampingFraction: 0.74)
    /// Fast pointer hover transition with zero sluggish bounce.
    static let hoverEase = Animation.easeOut(duration: 0.14)
    static let strokeDim = Animation.easeOut(duration: 0.16)
}

/// Centralized optical lighting, Fresnel bezel, typography scale, and adaptive Display P3 color tokens
/// for both *Claro piedra* (Light) and *Oscuro neutro* (Dark) studio themes.
enum LiquidGlassTokens {
    // MARK: - Semantic Typography Scale

    /// Text scale: 10 pt floor for all readable text (legibility over translucent glass on bright
    /// paper), body at 12 pt. Legacy `micro`/`tiny`/`nano` names alias the 10 pt caption size.
    enum Typography {
        static let aboutTitle = Font.system(size: 19, weight: .semibold)
        static let sheetTitle = Font.system(size: 16, weight: .semibold)
        static let panelTitle = Font.system(size: 13.5, weight: .semibold)
        static let panelHeading = Font.system(size: 13, weight: .semibold)
        static let controlTitle = Font.system(size: 12, weight: .semibold)
        static let body = Font.system(size: 12, weight: .regular)
        static let bodyMedium = Font.system(size: 12, weight: .medium)
        static let bodySemibold = Font.system(size: 12, weight: .semibold)
        static let label = Font.system(size: 11, weight: .regular)
        static let labelMedium = Font.system(size: 11, weight: .medium)
        static let labelSemibold = Font.system(size: 11, weight: .semibold)
        static let compactMedium = Font.system(size: 11, weight: .medium)
        static let compactSemibold = Font.system(size: 11, weight: .semibold)
        static let sectionHeader = Font.system(size: 10, weight: .semibold)
        static let caption = Font.system(size: 10, weight: .regular)
        static let captionMedium = Font.system(size: 10, weight: .medium)
        static let captionSemibold = Font.system(size: 10, weight: .semibold)
        static let micro = Font.system(size: 10, weight: .regular)
        static let microMedium = Font.system(size: 10, weight: .medium)
        static let microSemibold = Font.system(size: 10, weight: .semibold)
        static let tiny = Font.system(size: 10, weight: .medium)
        static let tinySemibold = Font.system(size: 10, weight: .semibold)
        static let nano = Font.system(size: 10, weight: .semibold)

        static let monoBody = Font.system(size: 11, weight: .regular, design: .monospaced)
        static let monoMetric = Font.system(size: 11, weight: .semibold, design: .monospaced)
        static let monoLabel = Font.system(size: 11, weight: .semibold, design: .monospaced)
        static let monoBadge = Font.system(size: 10, weight: .semibold, design: .monospaced)
        static let monoCaption = Font.system(size: 10, weight: .regular, design: .monospaced)
        static let monoCaptionSemibold = Font.system(size: 10, weight: .semibold, design: .monospaced)
        static let monoMicro = Font.system(size: 10, weight: .medium, design: .monospaced)
        static let roundedHUD = Font.system(size: 11, design: .rounded)
        static let roundedChip = Font.system(size: 10, weight: .semibold, design: .rounded)

        static let iconLarge = Font.system(size: 15, weight: .semibold)
        static let iconMedium = Font.system(size: 14, weight: .medium)
        static let iconStandard = Font.system(size: 13, weight: .semibold)
        static let iconCompact = Font.system(size: 12, weight: .medium)
        static let iconSmall = Font.system(size: 11, weight: .medium)
        static let iconMicro = Font.system(size: 9.5, weight: .semibold)
    }

    // MARK: - Semantic Display P3 Color Tokens

    enum Palette {
        static func wetActive(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
            LiquidGlassTokens.color(.wet, for: scheme, contrast: contrast)
        }

        static func warningAmber(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
            LiquidGlassTokens.color(.warning, for: scheme, contrast: contrast)
        }

        static func dryNeutral(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
            LiquidGlassTokens.color(.dry, for: scheme, contrast: contrast)
        }

        static func studioGold(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
            LiquidGlassTokens.color(.highlight, for: scheme, contrast: contrast)
        }

        static func destructive(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
            LiquidGlassTokens.color(.destructive, for: scheme, contrast: contrast)
        }

        static func healthyGreen(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
            LiquidGlassTokens.color(.success, for: scheme, contrast: contrast)
        }

        static func neutralBadgeFill(for scheme: ColorScheme) -> Color {
            scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055)
        }

        static func paperSilhouetteFill(for scheme: ColorScheme, isSelected: Bool) -> LinearGradient {
            if scheme == .dark {
                return LinearGradient(
                    colors: [
                        Color(.displayP3, red: 0.94, green: 0.93, blue: 0.90, opacity: isSelected ? 0.96 : 0.78),
                        Color(.displayP3, red: 0.86, green: 0.85, blue: 0.81, opacity: isSelected ? 0.92 : 0.70),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            } else {
                return LinearGradient(
                    colors: [
                        Color(.displayP3, red: 0.995, green: 0.992, blue: 0.985, opacity: 1.0),
                        Color(.displayP3, red: 0.945, green: 0.938, blue: 0.920, opacity: 1.0),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }

    /// High-contrast optical accent foreground for active pills, badges, and links in both themes.
    /// Prevents deep system-blue-on-dark-glass muddiness in Dark Mode while staying crisp in Light Mode.
    static func accentForeground(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        LiquidGlassColorTokens.accentForeground(for: scheme, contrast: contrast)
    }

    /// Smoked dark-mode adaptive obsidian tint so Liquid Glass panels overlapping bright white
    /// cotton paper stay evenly legible and richly smoked while retaining genuine GPU refraction.
    static func darkAdaptiveGlassTint(for scheme: ColorScheme) -> Color? {
        scheme == .dark
            ? Color(.displayP3, red: 0.068, green: 0.072, blue: 0.082, opacity: 0.46)
            : nil
    }

    /// Thick blown-glass overhead-lit Fresnel outer rim catching bright sunlit white along the upper-left
    /// curve, subtle cool silver-slate glass thickness along the side, and luminous ice bounce below.
    static func bezelRim(
        for scheme: ColorScheme,
        accent: Color? = nil,
        isSelected: Bool = false,
        highContrast: Bool = false
    ) -> LinearGradient {
        LiquidGlassColorTokens.bezelRim(
            for: scheme,
            accent: accent,
            isSelected: isSelected,
            highContrast: highContrast
        )
    }

    /// Secondary inner sculpted Fresnel catchlight & cool icy-aqua lower refractive edge bounce.
    static func innerBevelCatchlight(
        for scheme: ColorScheme,
        accent: Color? = nil
    ) -> LinearGradient {
        if scheme == .dark {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.32),
                    Color.white.opacity(0.05),
                    Color.clear,
                    (accent ?? aquaCeruleanLight).opacity(0.24),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.86),
                    Color.white.opacity(0.18),
                    Color.clear,
                    (accent ?? Color(.displayP3, red: 0.66, green: 0.89, blue: 0.99, opacity: 1.0)).opacity(0.36),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    /// Curved upper-edge internal light catchlight sheen giving blown-glass thickness to floating capsules.
    static func upperGlassCatchlight(for scheme: ColorScheme) -> LinearGradient {
        if scheme == .dark {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.16),
                    Color.white.opacity(0.04),
                    Color.clear,
                ],
                startPoint: .top,
                endPoint: UnitPoint(x: 0.5, y: 0.42)
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.46),
                    Color.white.opacity(0.12),
                    Color.clear,
                ],
                startPoint: .top,
                endPoint: UnitPoint(x: 0.5, y: 0.40)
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
                    Color.white.opacity(reduceTransparency ? 0.16 : 0.105),
                    Color.white.opacity(reduceTransparency ? 0.09 : 0.050),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.white.opacity(reduceTransparency ? 0.84 : 0.64),
                    Color(.displayP3, red: 0.965, green: 0.975, blue: 0.985, opacity: reduceTransparency ? 0.72 : 0.42),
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

    /// Radiant AQUA • Atelier sky-cerulean aquatic fill endpoints (soft translucent icy-sky glow).
    static var aquaCeruleanLight: Color { LiquidGlassColorTokens.aquaCeruleanLight }
    static var aquaCeruleanDeep: Color { LiquidGlassColorTokens.aquaCeruleanDeep }

    /// Subtle solid/frosted surface wash ONLY for macOS 14–15 fallback or Reduce Transparency.
    static func fallbackSurfaceWash(for scheme: ColorScheme, reduceTransparency: Bool) -> Color {
        LiquidGlassColorTokens.fallbackSurfaceWash(for: scheme, reduceTransparency: reduceTransparency)
    }

    /// Bright, luminous translucent sunlit studio frost wash for the full-height AQUA Atelier sidebar panel.
    static func sidebarSurfaceWash(for scheme: ColorScheme, reduceTransparency: Bool) -> LinearGradient {
        if reduceTransparency {
            let base = fallbackSurfaceWash(for: scheme, reduceTransparency: true)
            return LinearGradient(colors: [base, base], startPoint: .top, endPoint: .bottom)
        }
        if scheme == .dark {
            return LinearGradient(
                colors: [
                    Color(.displayP3, red: 0.115, green: 0.122, blue: 0.136, opacity: 0.40),
                    Color(.displayP3, red: 0.088, green: 0.094, blue: 0.106, opacity: 0.48),
                    Color(.displayP3, red: 0.105, green: 0.112, blue: 0.124, opacity: 0.44),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color(.displayP3, red: 0.988, green: 0.992, blue: 0.996, opacity: 0.52),
                    Color(.displayP3, red: 0.966, green: 0.972, blue: 0.978, opacity: 0.38),
                    Color(.displayP3, red: 0.982, green: 0.986, blue: 0.990, opacity: 0.46),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

// MARK: - Live Behind-Window Architectural Frosted Glass Studio Backdrop

private struct StudioBehindWindowBlurRepresentable: NSViewRepresentable {
    let theme: StudioThemeChoice

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        view.material = .hudWindow
        view.appearance = NSAppearance(named: theme == .lightStone ? .aqua : .darkAqua)
        view.isEmphasized = false
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.blendingMode != .behindWindow {
            nsView.blendingMode = .behindWindow
        }
        if nsView.state != .followsWindowActiveState {
            nsView.state = .followsWindowActiveState
        }
        if nsView.material != .hudWindow {
            nsView.material = .hudWindow
        }
        let targetAppearanceName: NSAppearance.Name = theme == .lightStone ? .aqua : .darkAqua
        if nsView.appearance?.name != targetAppearanceName {
            nsView.appearance = NSAppearance(named: targetAppearanceName)
        }
    }
}

/// Single-tree replacement for `ViewThatFits(in: .vertical) { content; ScrollView { content } }`:
/// hugs natural content height up to `maxHeight` and enables scrolling only on overflow without
/// instantiating/measuring two complete copies of heavy subtrees (such as `MixingTrayCanvasView`
/// or multi-slider popovers).
struct AdaptiveVerticalScrollContainer<Content: View>: View {
    let maxHeight: CGFloat
    var showsIndicators: Bool = false
    var showOverflowEdgeMask: Bool = false
    @ViewBuilder let content: () -> Content

    private var _measuredHeight = SwiftUI.State<CGFloat?>(initialValue: nil)
    private var measuredHeight: CGFloat? {
        get { _measuredHeight.wrappedValue }
        nonmutating set { _measuredHeight.wrappedValue = newValue }
    }

    init(
        maxHeight: CGFloat,
        showsIndicators: Bool = false,
        showOverflowEdgeMask: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.maxHeight = maxHeight
        self.showsIndicators = showsIndicators
        self.showOverflowEdgeMask = showOverflowEdgeMask
        self.content = content
    }

    var body: some View {
        let needsScroll = (measuredHeight ?? 0) > maxHeight + 0.5
        let scroll = ScrollView(.vertical, showsIndicators: showsIndicators && needsScroll) {
            content()
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { updateMeasuredHeight(proxy.size.height) }
                            .onChange(of: proxy.size.height) { _, newHeight in
                                updateMeasuredHeight(newHeight)
                            }
                    }
                )
                .padding(.vertical, showOverflowEdgeMask && needsScroll ? 8 : 0)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDisabled(!needsScroll)
        .frame(height: measuredHeight.map { min($0, maxHeight) })
        .frame(maxHeight: maxHeight)

        if showOverflowEdgeMask && needsScroll {
            scroll.mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.03),
                        .init(color: .black, location: 0.97),
                        .init(color: .clear, location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        } else {
            scroll
        }
    }

    private func updateMeasuredHeight(_ height: CGFloat) {
        guard height.isFinite, height > 0 else { return }
        if let current = measuredHeight, abs(current - height) < 0.5 {
            return
        }
        measuredHeight = height
    }
}

/// Visual frosting intensity for `StudioGlassBackdropView`.
/// - `.studio`: Airy behind-window architectural glass surround for the main painting studio.
/// - `.utilityPanel`: Slightly calmer frosted veil for auxiliary panels (`ReferenceImageWindowView`, `AboutView`)
///   so controls and legal copy stay effortlessly legible over any desktop wallpaper.
typealias BackdropIntensity = StudioGlassBackdropView.BackdropIntensity

/// Full-bleed sunlit translucent frosted-glass architectural window backdrop.
/// Uses live `.behindWindow` `NSVisualEffectView` topped with a luminous pearlescent alabaster-ice
/// (Light) or smoked obsidian-slate (Dark) glass veil, cleanly falling back to opaque studio stone
/// when macOS *Reduce Transparency* is enabled.
struct StudioGlassBackdropView: View {
    enum BackdropIntensity: Sendable, Hashable {
        case studio
        case utilityPanel
    }

    let theme: StudioThemeChoice
    let intensity: BackdropIntensity

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(theme: StudioThemeChoice, intensity: BackdropIntensity = .studio) {
        self.theme = theme
        self.intensity = intensity
    }

    private var veilColors: [Color] {
        switch (theme, intensity) {
        case (.lightStone, .studio):
            return [
                Color(.displayP3, red: 0.985, green: 0.988, blue: 0.992, opacity: 0.38),
                Color(.displayP3, red: 0.955, green: 0.960, blue: 0.966, opacity: 0.24),
                Color(.displayP3, red: 0.972, green: 0.974, blue: 0.978, opacity: 0.32),
            ]
        case (.lightStone, .utilityPanel):
            return [
                Color(.displayP3, red: 0.985, green: 0.988, blue: 0.992, opacity: 0.62),
                Color(.displayP3, red: 0.962, green: 0.966, blue: 0.972, opacity: 0.54),
                Color(.displayP3, red: 0.975, green: 0.978, blue: 0.982, opacity: 0.60),
            ]
        case (.darkNeutral, .studio):
            return [
                Color(.displayP3, red: 0.105, green: 0.112, blue: 0.125, opacity: 0.38),
                Color(.displayP3, red: 0.075, green: 0.080, blue: 0.090, opacity: 0.46),
                Color(.displayP3, red: 0.062, green: 0.066, blue: 0.076, opacity: 0.52),
            ]
        case (.darkNeutral, .utilityPanel):
            return [
                Color(.displayP3, red: 0.105, green: 0.112, blue: 0.125, opacity: 0.60),
                Color(.displayP3, red: 0.078, green: 0.084, blue: 0.095, opacity: 0.68),
                Color(.displayP3, red: 0.064, green: 0.068, blue: 0.078, opacity: 0.72),
            ]
        }
    }

    private var overheadGlowColors: [Color] {
        switch (theme, intensity) {
        case (.lightStone, .studio):
            return [
                Color.white.opacity(0.24),
                Color(.displayP3, red: 0.94, green: 0.97, blue: 1.0, opacity: 0.08),
                Color.clear,
            ]
        case (.lightStone, .utilityPanel):
            return [
                Color.white.opacity(0.18),
                Color(.displayP3, red: 0.94, green: 0.97, blue: 1.0, opacity: 0.05),
                Color.clear,
            ]
        case (.darkNeutral, .studio):
            return [
                Color(.displayP3, red: 0.30, green: 0.36, blue: 0.44, opacity: 0.14),
                Color.clear,
            ]
        case (.darkNeutral, .utilityPanel):
            return [
                Color(.displayP3, red: 0.30, green: 0.36, blue: 0.44, opacity: 0.10),
                Color.clear,
            ]
        }
    }

    var body: some View {
        ZStack {
            if reduceTransparency {
                Color(nsColor: theme.windowBackgroundColor)
            } else {
                StudioBehindWindowBlurRepresentable(theme: theme)

                // Sunlit architectural frosted-glass veil allowing desktop light & color to breathe softly through
                LinearGradient(
                    colors: veilColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                // Subtle overhead sunlit studio glow across the upper-left glass plane
                RadialGradient(
                    colors: overheadGlowColors,
                    center: UnitPoint(x: 0.18, y: 0.06),
                    startRadius: 20,
                    endRadius: intensity == .utilityPanel ? 420 : 680
                )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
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
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

// MARK: - Native Glass Surface Modifiers (macOS 26+ `.glassEffect` + macOS 14–15 Fallback)

fileprivate struct LiquidGlassShapeModifier<S: InsettableShape>: ViewModifier {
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
        let outerRimWidth: CGFloat = increaseContrast ? 1.75 : max(strokeWidth * 1.65, 1.45)
        let innerBevelInset: CGFloat = max(outerRimWidth * 0.95, 1.4)
        let outerRim = LiquidGlassTokens.bezelRim(
            for: colorScheme,
            accent: tint,
            isSelected: tint != nil && interactive,
            highContrast: increaseContrast
        )
        let innerCatchlight = LiquidGlassTokens.innerBevelCatchlight(
            for: colorScheme,
            accent: tint
        )

        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !reduceTransparency {
            let base: Glass = tone == .clear ? .clear : .regular
            let effectiveTint: Color? = tint ?? (tone == .regular ? LiquidGlassTokens.darkAdaptiveGlassTint(for: colorScheme) : nil)
            let tinted: Glass = effectiveTint.map { base.tint($0) } ?? base
            let resolved: Glass = interactive ? tinted.interactive() : tinted

            content
                .background(
                    ZStack {
                        if colorScheme == .dark && tone == .regular && shadowRadius >= 20 {
                            shape
                                .fill(
                                    Color(
                                        .displayP3,
                                        red: 0.068,
                                        green: 0.072,
                                        blue: 0.082,
                                        opacity: reduceTransparency ? 0.88 : 0.24
                                    )
                                )
                        }

                        shape
                            .inset(by: 1.2)
                            .fill(LiquidGlassTokens.upperGlassCatchlight(for: colorScheme))
                            .opacity(reduceTransparency ? 0.25 : 0.72)
                    }
                    .allowsHitTesting(false)
                )
                .glassEffect(resolved, in: shape)
                .overlay(
                    ZStack {
                        // Inner bright curved specular catchlight & cool icy-aqua lower refractive bounce
                        shape
                            .inset(by: innerBevelInset)
                            .strokeBorder(innerCatchlight, lineWidth: 1.05)

                        // Outer thick gleaming white-silver Fresnel glass rim
                        shape
                            .strokeBorder(outerRim, lineWidth: outerRimWidth)
                            .opacity(increaseContrast ? 0.96 : (colorScheme == .dark ? 0.82 : 0.94))
                    }
                    .allowsHitTesting(false)
                )
                .shadow(
                    color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: shadowRadius > 16 ? 0.95 : 0.72),
                    radius: shadowRadius,
                    y: shadowY
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.26 : 0.08),
                    radius: 3.0,
                    y: 1.5
                )
        } else {
            fallbackBody(
                content: content,
                outerRim: outerRim,
                outerRimWidth: outerRimWidth,
                innerCatchlight: innerCatchlight,
                innerBevelInset: innerBevelInset
            )
        }
        #else
        fallbackBody(
            content: content,
            outerRim: outerRim,
            outerRimWidth: outerRimWidth,
            innerCatchlight: innerCatchlight,
            innerBevelInset: innerBevelInset
        )
        #endif
    }

    @ViewBuilder
    private func fallbackBody(
        content: Content,
        outerRim: LinearGradient,
        outerRimWidth: CGFloat,
        innerCatchlight: LinearGradient,
        innerBevelInset: CGFloat
    ) -> some View {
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
                        shape
                            .inset(by: 1.2)
                            .fill(LiquidGlassTokens.upperGlassCatchlight(for: colorScheme))
                    }
                }
            )
            .overlay(
                ZStack {
                    shape
                        .inset(by: innerBevelInset)
                        .strokeBorder(innerCatchlight, lineWidth: 1.05)

                    shape
                        .strokeBorder(outerRim, lineWidth: outerRimWidth)
                }
                .allowsHitTesting(false)
            )
            .shadow(
                color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: shadowRadius > 16 ? 1.0 : 0.78),
                radius: shadowRadius,
                y: shadowY
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.09),
                radius: 3.0,
                y: 1.5
            )
    }
}

/// High-clarity crystal optical lens modifier used for floating magnifying thumbs (`AtelierSlider`)
/// and traveling segmented control lenses (`LiquidGlassSegmentedControl`).
fileprivate struct LiquidGlassLensModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool
    let isProminent: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !reduceTransparency {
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
            fallbackLensBody(content: content)
        }
        #else
        fallbackLensBody(content: content)
        #endif
    }

    @ViewBuilder
    private func fallbackLensBody(content: Content) -> some View {
        content
            .background(
                ZStack {
                    if reduceTransparency {
                        shape.fill(LiquidGlassTokens.fallbackSurfaceWash(for: colorScheme, reduceTransparency: true))
                    } else {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(LiquidGlassTokens.lensSpecularGlaze(for: colorScheme))
                        if let tint {
                            shape.fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.12))
                        }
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

/// Specular inner glass card/chip surface designed to live cleanly inside floating Liquid Glass panels,
/// native popovers, and modal sheets without muddy double-blur.
fileprivate struct LiquidGlassInnerCardModifier: ViewModifier {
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
                ZStack {
                    shape.fill(
                        LiquidGlassTokens.innerCardFill(
                            for: colorScheme,
                            isSelected: isSelected,
                            accent: accent,
                            reduceTransparency: reduceTransparency
                        )
                    )
                    if !reduceTransparency {
                        shape
                            .inset(by: 1.0)
                            .fill(LiquidGlassTokens.upperGlassCatchlight(for: colorScheme))
                            .opacity(0.45)
                    }
                }
            )
            .overlay(
                ZStack {
                    shape
                        .inset(by: 1.1)
                        .strokeBorder(
                            LiquidGlassTokens.innerBevelCatchlight(for: colorScheme, accent: isSelected ? accent : nil),
                            lineWidth: 0.75
                        )
                        .opacity(0.65)

                    shape
                        .strokeBorder(
                            LiquidGlassTokens.bezelRim(
                                for: colorScheme,
                                accent: accent,
                                isSelected: isSelected,
                                highContrast: increaseContrast
                            ),
                            lineWidth: isSelected ? 1.3 : 1.05
                        )
                }
                .allowsHitTesting(false)
            )
            .shadow(
                color: isSelected
                    ? accent.opacity(colorScheme == .dark ? 0.26 : 0.16)
                    : Color.black.opacity(colorScheme == .dark ? 0.22 : 0.065),
                radius: isSelected ? 7 : 4.5,
                y: isSelected ? 2.5 : 1.5
            )
    }
}

/// Recessed translucent glass well/basin for grouped trays, shortcut sections, and interactive plot frames.
fileprivate struct LiquidGlassWellModifier: ViewModifier {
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
            .animation(reduceMotion ? nil : LiquidGlassMotion.pressSpring, value: configuration.isPressed)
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

    /// Liquid Glass panel growing out of the studio sidebar: square on the attached edge, rounded on the free one.
    func liquidGlassAttachedPanel(
        sidebarOnRight: Bool,
        cornerRadius: CGFloat = 24,
        shadowRadius: CGFloat = 28,
        shadowY: CGFloat = 12
    ) -> some View {
        let leading = sidebarOnRight ? cornerRadius : 0
        let trailing = sidebarOnRight ? 0 : cornerRadius
        return modifier(
            LiquidGlassShapeModifier(
                shape: UnevenRoundedRectangle(
                    topLeadingRadius: leading,
                    bottomLeadingRadius: leading,
                    bottomTrailingRadius: trailing,
                    topTrailingRadius: trailing,
                    style: .continuous
                ),
                tone: .regular,
                tint: nil,
                interactive: false,
                shadowRadius: shadowRadius,
                shadowY: shadowY,
                strokeWidth: 0.85
            )
        )
    }

    /// Lets a pigment travel between its folded kidney well and its unfolded porcelain pan.
    /// Passing `nil` (Reduce Motion) leaves a plain cross-fade.
    @ViewBuilder
    func paletteTravel(id: Int, in namespace: Namespace.ID?) -> some View {
        if let namespace {
            matchedGeometryEffect(id: "palettePigment-\(id)", in: namespace, properties: .position)
        } else {
            self
        }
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
        #if compiler(>=6.2)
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
        #else
        self
        #endif
    }

    /// Unites related glass views into a single coalescing droplet body inside `LiquidGlassContainer` (macOS 26+).
    @ViewBuilder
    func liquidGlassUnion<ID: Hashable & Sendable>(
        id: ID,
        namespace: Namespace.ID
    ) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.glassEffectUnion(id: id, namespace: namespace)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Native macOS 26 `.glass` / `.glassProminent` button styling with crisp fallback on macOS 14–15.
    @ViewBuilder
    func liquidGlassNativeButton(prominent: Bool = false, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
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
            fallbackNativeButton(prominent: prominent, tint: tint)
        }
        #else
        fallbackNativeButton(prominent: prominent, tint: tint)
        #endif
    }

    @ViewBuilder
    private func fallbackNativeButton(prominent: Bool, tint: Color?) -> some View {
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

    /// Applies transparent Liquid Glass backdrop integration to popovers and sheets on macOS 26+
    /// with smoked dark-mode legibility stabilization over bright cotton paper, while preserving
    /// clean material readability on macOS 14–15.
    func liquidGlassPopoverSurface() -> some View {
        modifier(LiquidGlassPopoverSurfaceModifier())
    }

    /// Full-height luminous frosted Liquid Glass studio sidebar pinned to the right (or left)
    /// edge of the studio window, with an adaptive readability wash and a crisp 1pt vertical
    /// specular glass seam on its inner edge. Pass `seamCutoutRange` to smoothly feather the
    /// vertical seam where the cantilevered crystal kidney palette bridges out into the studio.
    func liquidGlassSidebarPanel(
        onRight: Bool,
        seamCutoutRange: ClosedRange<CGFloat>? = nil
    ) -> some View {
        modifier(LiquidGlassSidebarPanelModifier(onRight: onRight, seamCutoutRange: seamCutoutRange))
    }

    /// Sculptural horizontal water-glass ribbon (`OrganicLiquidRibbonShape`) with native
    /// macOS 26 `.glassEffect`, glossy upper meniscus catchlight arc, Fresnel bevel rim,
    /// and graceful macOS 14–15 material fallback.
    func liquidGlassOrganicRibbon(interactive: Bool = false) -> some View {
        modifier(LiquidGlassOrganicRibbonModifier(interactive: interactive))
    }
}

fileprivate struct LiquidGlassPopoverSurfaceModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if reduceTransparency {
                content
                    .background(
                        LiquidGlassTokens.fallbackSurfaceWash(for: colorScheme, reduceTransparency: true)
                            .ignoresSafeArea()
                    )
            } else {
                content
                    .background(
                        Group {
                            if colorScheme == .dark {
                                Color(
                                    .displayP3,
                                    red: 0.068,
                                    green: 0.072,
                                    blue: 0.082,
                                    opacity: 0.42
                                )
                                .ignoresSafeArea()
                            }
                        }
                    )
                    .presentationBackground(.clear)
            }
        } else {
            content
                .background(
                    Group {
                        if reduceTransparency {
                            LiquidGlassTokens.fallbackSurfaceWash(for: colorScheme, reduceTransparency: true)
                                .ignoresSafeArea()
                        } else if colorScheme == .dark {
                            Color(
                                .displayP3,
                                red: 0.068,
                                green: 0.072,
                                blue: 0.082,
                                opacity: 0.24
                            )
                            .ignoresSafeArea()
                        }
                    }
                )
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
            .font(LiquidGlassTokens.Typography.monoMicro)
            .monospacedDigit()
            .foregroundStyle(isActive ? accent : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        isActive
                            ? accent.opacity(colorScheme == .dark ? 0.24 : 0.16)
                            : LiquidGlassTokens.Palette.neutralBadgeFill(for: colorScheme)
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
                .accessibilityAddTraits(isSelected ? .isSelected : [])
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

/// Gleaming non-hit-testing 1.4pt sunlit crystal Fresnel perimeter rim + inner 0.7pt glass sheen
/// framing the main studio window or auxiliary utility panels.
struct LiquidGlassWindowBezel: View {
    let cornerRadiusOverride: CGFloat?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    init(cornerRadiusOverride: CGFloat? = nil) {
        self.cornerRadiusOverride = cornerRadiusOverride
    }

    private var cornerRadius: CGFloat {
        if let cornerRadiusOverride {
            return cornerRadiusOverride
        }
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
            // Outer 1.4pt gleaming crystal perimeter rim (bright top-left ice-white catchlight)
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.white.opacity(highContrast ? 0.56 : 0.42),
                                Color(.displayP3, red: 0.76, green: 0.88, blue: 0.98, opacity: highContrast ? 0.30 : 0.18),
                                Color.white.opacity(0.07),
                                Color(.displayP3, red: 0.70, green: 0.86, blue: 0.98, opacity: highContrast ? 0.34 : 0.22),
                            ]
                            : [
                                Color.white.opacity(0.98),
                                Color(.displayP3, red: 0.94, green: 0.97, blue: 1.0, opacity: highContrast ? 0.86 : 0.78),
                                Color(.displayP3, red: 0.62, green: 0.68, blue: 0.76, opacity: highContrast ? 0.28 : 0.16),
                                Color.white.opacity(highContrast ? 0.88 : 0.76),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.4
                )

            // Inner 0.7pt sunlit crystal bevel sheen along the upper & lower interior edge
            shape
                .inset(by: 1.4)
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.white.opacity(0.18),
                                Color.clear,
                                Color.clear,
                                Color(.displayP3, red: 0.62, green: 0.86, blue: 0.99, opacity: 0.10),
                            ]
                            : [
                                Color.white.opacity(0.62),
                                Color.white.opacity(0.12),
                                Color.clear,
                                Color(.displayP3, red: 0.72, green: 0.90, blue: 1.0, opacity: 0.24),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.7
                )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Sculptural molten horizontal water-glass ribbon silhouette with bulbous pillowy end lobes and
/// pronounced organic liquid-water undulations pinching smoothly at cluster waists and swelling
/// around the size spheres, water tumbler, and expressive brush.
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
        if r.width <= r.height * 1.3 {
            return Capsule(style: .continuous).path(in: r)
        }

        let w = r.width
        let h = r.height
        let endR = min(h * 0.50, w * 0.18)
        let amp = min(h * 0.11, 6.2)
        let xL = r.minX + endR
        let xR = r.maxX - endR
        let span = max(xR - xL, 0.001)

        // Bulbous pillowy end-lobe vertical extents
        let topLeftY = r.minY + amp * 0.04
        let botLeftY = r.maxY - amp * 0.04
        let topRightY = r.minY + amp * 0.02
        let botRightY = r.maxY - amp * 0.02
        let halfLeftH = (botLeftY - topLeftY) * 0.5
        let halfRightH = (botRightY - topRightY) * 0.5
        let kappa: CGFloat = 0.55228475

        // Top molten meniscus contour (C1 horizontal tangents at every organic crest & waist)
        // Swells over left spheres, pinches gracefully in left waist (~27%), swells over water drop/tumbler (~49%),
        // dips smoothly in right waist (~73%), and blooms into the bulbous right brush lobe.
        let t0 = CGPoint(x: xL, y: topLeftY)
        let t1 = CGPoint(x: xL + span * 0.27, y: r.minY + amp * 1.04)
        let t2 = CGPoint(x: xL + span * 0.49, y: r.minY + amp * 0.16)
        let t3 = CGPoint(x: xL + span * 0.73, y: r.minY + amp * 0.96)
        let t4 = CGPoint(x: xR, y: topRightY)

        // Bottom harmonic liquid belly mirroring surface tension across clusters
        let b4 = CGPoint(x: xR, y: botRightY)
        let b3 = CGPoint(x: xL + span * 0.74, y: r.maxY - amp * 0.86)
        let b2 = CGPoint(x: xL + span * 0.48, y: r.maxY - amp * 0.12)
        let b1 = CGPoint(x: xL + span * 0.28, y: r.maxY - amp * 0.92)
        let b0 = CGPoint(x: xL, y: botLeftY)

        func addSmoothWave(from a: CGPoint, to b: CGPoint, on path: inout Path) {
            let dx = b.x - a.x
            path.addCurve(
                to: b,
                control1: CGPoint(x: a.x + dx * 0.46, y: a.y),
                control2: CGPoint(x: b.x - dx * 0.46, y: b.y)
            )
        }

        var path = Path()
        path.move(to: t0)

        // Top undulating molten water edge (left -> right)
        addSmoothWave(from: t0, to: t1, on: &path)
        addSmoothWave(from: t1, to: t2, on: &path)
        addSmoothWave(from: t2, to: t3, on: &path)
        addSmoothWave(from: t3, to: t4, on: &path)

        // Right bulbous pillowy lobe
        let rightMid = CGPoint(x: r.maxX, y: r.midY)
        path.addCurve(
            to: rightMid,
            control1: CGPoint(x: xR + endR * kappa * 1.04, y: topRightY),
            control2: CGPoint(x: r.maxX, y: r.midY - halfRightH * kappa)
        )
        path.addCurve(
            to: b4,
            control1: CGPoint(x: r.maxX, y: r.midY + halfRightH * kappa),
            control2: CGPoint(x: xR + endR * kappa * 1.04, y: botRightY)
        )

        // Bottom undulating liquid edge (right -> left)
        addSmoothWave(from: b4, to: b3, on: &path)
        addSmoothWave(from: b3, to: b2, on: &path)
        addSmoothWave(from: b2, to: b1, on: &path)
        addSmoothWave(from: b1, to: b0, on: &path)

        // Left bulbous pillowy lobe
        let leftMid = CGPoint(x: r.minX, y: r.midY)
        path.addCurve(
            to: leftMid,
            control1: CGPoint(x: xL - endR * kappa * 1.04, y: botLeftY),
            control2: CGPoint(x: r.minX, y: r.midY + halfLeftH * kappa)
        )
        path.addCurve(
            to: t0,
            control1: CGPoint(x: r.minX, y: r.midY - halfLeftH * kappa),
            control2: CGPoint(x: xL - endR * kappa * 1.04, y: topLeftY)
        )

        path.closeSubpath()
        return path
    }
}

/// 5 delicate glistening crystal micro-water-droplets (2–5 pt) floating organically right off
/// the left and right outer edges of the bottom molten liquid ribbon (`allowsHitTesting(false)`).
struct OrganicRibbonMicroDroplets: View {
    @Environment(\.colorScheme) private var colorScheme

    init() {}

    var body: some View {
        let dark = colorScheme == .dark
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height

            // 5 delicate outer crystal beads hugging left & right molten lobes
            let droplets: [(x: CGFloat, y: CGFloat, d: CGFloat)] = [
                (-7.0, h * 0.76, 4.6),
                (-4.5, h * 0.20, 2.5),
                (w + 6.5, h * 0.22, 4.9),
                (w + 8.5, h * 0.69, 3.4),
                (w + 13.5, h * 0.44, 2.2),
            ]

            ZStack {
                ForEach(0..<droplets.count, id: \.self) { index in
                    let drop = droplets[index]
                    microCrystalBead(diameter: drop.d, dark: dark)
                        .position(x: drop.x, y: drop.y)
                }
            }
            .frame(width: w, height: h)
        }
        .allowsHitTesting(false)
    }

    private func microCrystalBead(diameter d: CGFloat, dark: Bool) -> some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: dark
                            ? [
                                Color.white.opacity(0.88),
                                Color(.displayP3, red: 0.62, green: 0.88, blue: 1.0, opacity: 0.56),
                                Color(.displayP3, red: 0.26, green: 0.60, blue: 0.88, opacity: 0.46),
                            ]
                            : [
                                Color.white.opacity(0.98),
                                Color(.displayP3, red: 0.74, green: 0.91, blue: 0.99, opacity: 0.64),
                                Color(.displayP3, red: 0.48, green: 0.66, blue: 0.80, opacity: 0.42),
                            ],
                        center: UnitPoint(x: 0.34, y: 0.30),
                        startRadius: 0.1,
                        endRadius: d * 0.72
                    )
                )

            // Pinpoint top-left crystal catchlight
            Circle()
                .fill(Color.white.opacity(dark ? 0.92 : 1.0))
                .frame(width: max(d * 0.34, 0.9), height: max(d * 0.34, 0.9))
                .offset(x: -d * 0.17, y: -d * 0.18)

            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: dark
                            ? [Color.white.opacity(0.75), Color(.displayP3, red: 0.58, green: 0.86, blue: 1.0, opacity: 0.40)]
                            : [Color.white.opacity(0.96), Color(.displayP3, red: 0.38, green: 0.56, blue: 0.72, opacity: 0.38)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.65
                )
        }
        .frame(width: d, height: d)
        .shadow(
            color: Color.black.opacity(dark ? 0.40 : 0.16),
            radius: max(d * 0.35, 1.0),
            y: 0.9
        )
    }
}

/// Glossy top water-meniscus catchlight arc & cool icy-aqua lower inner refraction hugging
/// `OrganicLiquidRibbonShape`.
private struct OrganicRibbonMeniscusHighlight: View {
    let colorScheme: ColorScheme

    var body: some View {
        ZStack {
            // Luminous curved top meniscus sheen
            OrganicLiquidRibbonShape()
                .inset(by: 1.6)
                .fill(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.white.opacity(0.30),
                                Color.white.opacity(0.08),
                                Color.clear,
                            ]
                            : [
                                Color.white.opacity(0.84),
                                Color.white.opacity(0.24),
                                Color.clear,
                            ],
                        startPoint: .top,
                        endPoint: UnitPoint(x: 0.5, y: 0.46)
                    )
                )
                .mask(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.35),
                            Color.white,
                            Color.white,
                            Color.white,
                            Color.white.opacity(0.35),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )

            // Cool icy-aqua inner lower refractive bounce along the bottom undulating belly
            OrganicLiquidRibbonShape()
                .inset(by: 1.8)
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.white.opacity(0.42),
                                Color.clear,
                                Color(.displayP3, red: 0.56, green: 0.88, blue: 1.0, opacity: 0.36),
                            ]
                            : [
                                Color.white.opacity(0.94),
                                Color.white.opacity(0.14),
                                Color(.displayP3, red: 0.62, green: 0.88, blue: 0.99, opacity: 0.52),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.25
                )
        }
        .allowsHitTesting(false)
    }
}

fileprivate struct LiquidGlassOrganicRibbonModifier: ViewModifier {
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
                    Color.white.opacity(increaseContrast ? 0.64 : 0.54),
                    LiquidGlassTokens.aquaCeruleanLight.opacity(0.30),
                    Color.white.opacity(0.12),
                    Color(.displayP3, red: 0.60, green: 0.88, blue: 1.0, opacity: 0.38),
                ]
                : [
                    Color.white.opacity(0.99),
                    Color(.displayP3, red: 0.94, green: 0.98, blue: 1.0, opacity: 0.84),
                    Color(.displayP3, red: 0.44, green: 0.64, blue: 0.80, opacity: increaseContrast ? 0.42 : 0.28),
                    Color.white.opacity(0.92),
                ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        let rimWidth: CGFloat = increaseContrast ? 1.85 : 1.6

        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !reduceTransparency {
            let base: Glass = .regular
            let tinted: Glass = LiquidGlassTokens.darkAdaptiveGlassTint(for: colorScheme).map { base.tint($0) } ?? base
            let resolved: Glass = interactive ? tinted.interactive() : tinted

            content
                .glassEffect(resolved, in: shape)
                .overlay(OrganicRibbonMeniscusHighlight(colorScheme: colorScheme))
                .overlay(
                    shape
                        .strokeBorder(bezelGradient, lineWidth: rimWidth)
                        .allowsHitTesting(false)
                )
                .shadow(
                    color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: 0.96),
                    radius: 20,
                    y: 8
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.09),
                    radius: 3.5,
                    y: 1.8
                )
        } else {
            fallbackRibbonBody(content: content, shape: shape, bezelGradient: bezelGradient, rimWidth: rimWidth)
        }
        #else
        fallbackRibbonBody(content: content, shape: shape, bezelGradient: bezelGradient, rimWidth: rimWidth)
        #endif
    }

    @ViewBuilder
    private func fallbackRibbonBody(
        content: Content,
        shape: OrganicLiquidRibbonShape,
        bezelGradient: LinearGradient,
        rimWidth: CGFloat
    ) -> some View {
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
                    .strokeBorder(bezelGradient, lineWidth: rimWidth)
                    .allowsHitTesting(false)
            )
            .shadow(
                color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: 1.0),
                radius: 20,
                y: 8
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.10),
                radius: 3.5,
                y: 1.8
            )
    }
}

fileprivate struct LiquidGlassSidebarPanelModifier: ViewModifier {
    let onRight: Bool
    let seamCutoutRange: ClosedRange<CGFloat>?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var innerEdgeAlignment: Alignment {
        onRight ? .leading : .trailing
    }

    /// Gleaming 1.5pt vertical white-crystal specular divider seam flanked by a delicate depth bevel.
    /// When `seamCutoutRange` is active, smoothly feathers out across the cantilevered crystal kidney
    /// bridge so no harsh razor line bisects the translucent palette glass.
    private var innerSeamView: some View {
        let highContrast = colorSchemeContrast == .increased
        let rawSeam = HStack(spacing: 0) {
            if !onRight {
                Rectangle()
                    .fill(Color.black.opacity(colorScheme == .dark ? 0.28 : 0.065))
                    .frame(width: 0.5)
            }

            LinearGradient(
                colors: colorScheme == .dark
                    ? [
                        Color.white.opacity(highContrast ? 0.56 : 0.42),
                        Color(.displayP3, red: 0.78, green: 0.90, blue: 1.0, opacity: highContrast ? 0.38 : 0.24),
                        Color.white.opacity(highContrast ? 0.30 : 0.18),
                        Color(.displayP3, red: 0.74, green: 0.88, blue: 0.98, opacity: highContrast ? 0.42 : 0.28),
                    ]
                    : [
                        Color.white.opacity(0.99),
                        Color.white.opacity(0.90),
                        Color(.displayP3, red: 0.88, green: 0.93, blue: 0.97, opacity: highContrast ? 0.72 : 0.62),
                        Color.white.opacity(0.92),
                    ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(width: 1.5)

            if onRight {
                Rectangle()
                    .fill(Color.black.opacity(colorScheme == .dark ? 0.28 : 0.065))
                    .frame(width: 0.5)
            }
        }

        return Group {
            if let range = seamCutoutRange {
                rawSeam.mask(
                    GeometryReader { proxy in
                        let h = max(proxy.size.height, 1)
                        let feather: CGFloat = 14
                        let fadeInStart = min(max((range.lowerBound - feather) / h, 0), 1)
                        let cutStart = min(max(range.lowerBound / h, fadeInStart), 1)
                        let cutEnd = min(max(range.upperBound / h, cutStart), 1)
                        let fadeOutEnd = min(max((range.upperBound + feather) / h, cutEnd), 1)
                        LinearGradient(
                            stops: [
                                .init(color: .white, location: 0),
                                .init(color: .white, location: fadeInStart),
                                .init(color: .clear, location: cutStart),
                                .init(color: .clear, location: cutEnd),
                                .init(color: .white, location: fadeOutEnd),
                                .init(color: .white, location: 1),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                )
            } else {
                rawSeam
            }
        }
        .allowsHitTesting(false)
    }

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !reduceTransparency {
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
                    color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: 0.74),
                    radius: 22,
                    x: onRight ? -7 : 7,
                    y: 0
                )
        } else {
            fallbackSidebarBody(content: content)
        }
        #else
        fallbackSidebarBody(content: content)
        #endif
    }

    @ViewBuilder
    private func fallbackSidebarBody(content: Content) -> some View {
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
                color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: 0.82),
                radius: 22,
                x: onRight ? -7 : 7,
                y: 0
            )
    }
}

/// Sculptural AQUA • Atelier Liquid Glass pill toggle (`32×18pt` sculpted frosted crystal pill with
/// gleaming `14pt` pearl-crystal orb knob and optional leading SF Symbol icon).
struct AquaGlassToggle: View {
    let title: String
    let systemImage: String?
    @Binding var isOn: Bool
    let help: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    init(_ title: String, isOn: Binding<Bool>, systemImage: String? = nil, help: String = "") {
        self.title = title
        self.systemImage = systemImage
        self._isOn = isOn
        self.help = help
    }

    init(_ title: String, systemImage: String?, isOn: Binding<Bool>, help: String = "") {
        self.title = title
        self.systemImage = systemImage
        self._isOn = isOn
        self.help = help
    }

    init(_ title: String, isOn: Binding<Bool>, help: String, systemImage: String?) {
        self.title = title
        self.systemImage = systemImage
        self._isOn = isOn
        self.help = help
    }

    var body: some View {
        let trackShape = Capsule(style: .continuous)
        let knobDiameter: CGFloat = 14
        let trackWidth: CGFloat = 32
        let trackHeight: CGFloat = 18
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
                HStack(alignment: .center, spacing: 6) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(LiquidGlassTokens.Typography.labelMedium)
                            .foregroundStyle(
                                isOn
                                    ? AnyShapeStyle(LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast))
                                    : AnyShapeStyle(.secondary)
                            )
                            .frame(width: 16, alignment: .center)
                            .animation(reduceMotion ? .none : LiquidGlassMotion.hoverEase, value: isOn)
                    }

                    Text(title)
                        .font(LiquidGlassTokens.Typography.compactMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                }

                Spacer(minLength: 4)

                ZStack {
                    // Sculpted frosted crystal capsule pill track
                    trackShape
                        .fill(
                            isOn
                                ? AnyShapeStyle(
                                    LinearGradient(
                                        colors: colorScheme == .dark
                                            ? [
                                                Color(.displayP3, red: 0.36, green: 0.76, blue: 0.97, opacity: 0.72),
                                                Color(.displayP3, red: 0.56, green: 0.88, blue: 1.0, opacity: 0.88),
                                            ]
                                            : [
                                                Color(.displayP3, red: 0.70, green: 0.91, blue: 0.99, opacity: 0.78),
                                                Color(.displayP3, red: 0.42, green: 0.78, blue: 0.97, opacity: 0.88),
                                            ],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                : AnyShapeStyle(
                                    LinearGradient(
                                        colors: colorScheme == .dark
                                            ? [
                                                Color(.displayP3, red: 0.22, green: 0.25, blue: 0.30, opacity: reduceTransparency ? 0.86 : 0.44),
                                                Color(.displayP3, red: 0.16, green: 0.19, blue: 0.24, opacity: reduceTransparency ? 0.86 : 0.52),
                                            ]
                                            : [
                                                Color(.displayP3, red: 0.86, green: 0.89, blue: 0.93, opacity: reduceTransparency ? 0.85 : 0.46),
                                                Color(.displayP3, red: 0.94, green: 0.96, blue: 0.98, opacity: reduceTransparency ? 0.85 : 0.58),
                                            ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        )
                        .overlay(
                            // Glossy upper water-meniscus sheen
                            trackShape
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(isOn ? 0.52 : (colorScheme == .dark ? 0.16 : 0.55)),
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
                            // Fine white/silver crystal glass bevel rim
                            trackShape
                                .strokeBorder(
                                    isOn
                                        ? LinearGradient(
                                            colors: [
                                                Color.white.opacity(colorScheme == .dark ? 0.62 : 0.94),
                                                Color(.displayP3, red: 0.34, green: 0.68, blue: 0.90, opacity: 0.52),
                                            ],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                        : LinearGradient(
                                            colors: colorScheme == .dark
                                                ? [
                                                    Color.white.opacity(colorSchemeContrast == .increased ? 0.54 : 0.36),
                                                    Color.white.opacity(0.14),
                                                ]
                                                : [
                                                    Color(.displayP3, red: 0.62, green: 0.68, blue: 0.75, opacity: colorSchemeContrast == .increased ? 0.55 : 0.38),
                                                    Color.white.opacity(0.95),
                                                ],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                    lineWidth: colorSchemeContrast == .increased ? 1.15 : 0.95
                                )
                                .allowsHitTesting(false)
                        )
                        .shadow(
                            color: isOn
                                ? LiquidGlassTokens.aquaCeruleanDeep.opacity(colorScheme == .dark ? 0.40 : 0.26)
                                : Color.black.opacity(colorScheme == .dark ? 0.18 : 0.05),
                            radius: isOn ? 4.5 : 1.5,
                            y: 0.8
                        )

                    // Gleaming 14pt pearl-crystal orb knob
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: colorScheme == .dark
                                        ? [
                                            Color.white.opacity(0.92),
                                            Color(.displayP3, red: 0.78, green: 0.86, blue: 0.94, opacity: 0.68),
                                            Color(.displayP3, red: 0.42, green: 0.52, blue: 0.64, opacity: 0.52),
                                        ]
                                        : [
                                            Color.white.opacity(0.99),
                                            Color(.displayP3, red: 0.94, green: 0.97, blue: 0.99, opacity: 0.92),
                                            Color(.displayP3, red: 0.80, green: 0.86, blue: 0.92, opacity: 0.78),
                                        ],
                                    center: UnitPoint(x: 0.35, y: 0.28),
                                    startRadius: 0.5,
                                    endRadius: knobDiameter * 0.68
                                )
                            )

                        // Lower cool crystal refraction bounce
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        (isOn ? LiquidGlassTokens.aquaCeruleanLight : Color.white)
                                            .opacity(colorScheme == .dark ? 0.46 : 0.54),
                                        Color.clear,
                                    ],
                                    center: UnitPoint(x: 0.65, y: 0.76),
                                    startRadius: 0.2,
                                    endRadius: knobDiameter * 0.42
                                )
                            )

                        // Crisp top-left pearl catchlight crescent
                        Ellipse()
                            .fill(Color.white.opacity(colorScheme == .dark ? 0.88 : 0.99))
                            .frame(width: 4.4, height: 2.8)
                            .rotationEffect(.degrees(-28))
                            .offset(x: -2.0, y: -2.8)

                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: colorScheme == .dark
                                        ? [Color.white.opacity(0.84), Color.white.opacity(0.26)]
                                        : [Color.white.opacity(0.98), Color(.displayP3, red: 0.54, green: 0.62, blue: 0.72, opacity: 0.44)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.85
                            )
                    }
                    .frame(width: knobDiameter, height: knobDiameter)
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.20),
                        radius: 2.6,
                        y: 1.2
                    )
                    .offset(x: isOn ? travelOffset : -travelOffset)
                }
                .frame(width: trackWidth, height: trackHeight)
                .animation(reduceMotion ? .none : LiquidGlassMotion.lensSpring, value: isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.985))
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? StudioL10n.string("Activado") : StudioL10n.string("Desactivado"))
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Minimum Hit Target

extension View {
    /// Guarantees a 24 × 24 pt pointer/click area (WCAG 2.2 target size) around small icon buttons
    /// without changing their drawn size.
    func atelierHitTarget() -> some View {
        frame(minWidth: 24, minHeight: 24)
            .contentShape(Rectangle())
    }
}

// MARK: - Shared Core Display P3 Token Delegation

extension LiquidGlassTokens {
    typealias Ramp = LiquidGlassColorTokens.Ramp
    typealias Role = LiquidGlassColorTokens.Role
    typealias MediaPreview = LiquidGlassColorTokens.MediaPreview

    static func color(
        _ role: Role,
        for scheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard
    ) -> Color {
        LiquidGlassColorTokens.color(role, for: scheme, contrast: contrast)
    }
}
