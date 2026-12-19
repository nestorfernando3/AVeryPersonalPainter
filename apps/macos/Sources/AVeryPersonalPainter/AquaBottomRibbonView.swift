import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Reference box tracking active S/M/L tier crossings during horizontal sphere scrub for crisp haptics.
@MainActor
private final class RibbonScrubTierTracker {
    var lastTier: Int? = nil
}

/// Sculptural molten organic Liquid Glass bottom ribbon (`height: 60 pt`) centered directly beneath
/// the cotton canvas safe area, accented by delicate floating crystal micro-droplets around its outer edges.
/// Houses the exact 8-item AQUA • Atelier rhythm across 3 harmonious clusters:
/// 1. 3 lush 3D mercury-crystal size spheres (`12pt`, `18pt`, `26pt`) supporting tap-snap & 1:1 horizontal drag scrub,
/// 2. Large glossy 3D crystal Water Drop toggle + 3D crystal Water Tumbler rinse (`W`; `⌥+clic` dries instantly),
/// 3. 3 large dimensional calligraphic stroke icons (Fluid Wash, Dry Texture / Graphite, 20-Tool Gallery `B`).
struct AquaBottomRibbonView: View {
    @Bindable var model: StudioModel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var strokeNamespace
    @GestureState private var isScrubbingSize: Bool = false

    private var _rinsePulseCount = SwiftUI.State<Int>(initialValue: 0)
    private var _rinseRippleVisible = SwiftUI.State<Bool>(initialValue: false)
    private var _rinseRippleExpanded = SwiftUI.State<Bool>(initialValue: false)
    private var _rinseGlassBouncing = SwiftUI.State<Bool>(initialValue: false)
    private var _scrubTierTracker = SwiftUI.State<RibbonScrubTierTracker>(initialValue: RibbonScrubTierTracker())

    private var rinsePulseCount: Int {
        get { _rinsePulseCount.wrappedValue }
        nonmutating set { _rinsePulseCount.wrappedValue = newValue }
    }

    private var rinseRippleVisible: Bool {
        get { _rinseRippleVisible.wrappedValue }
        nonmutating set { _rinseRippleVisible.wrappedValue = newValue }
    }

    private var rinseRippleExpanded: Bool {
        get { _rinseRippleExpanded.wrappedValue }
        nonmutating set { _rinseRippleExpanded.wrappedValue = newValue }
    }

    private var rinseGlassBouncing: Bool {
        get { _rinseGlassBouncing.wrappedValue }
        nonmutating set { _rinseGlassBouncing.wrappedValue = newValue }
    }

    init(model: StudioModel) {
        self.model = model
    }

    private let sizeClusterWidth: CGFloat = 118

    /// Single mutually-exclusive active calligraphic stroke slot so the whisper-soft aqua-crystal
    /// cushion glides cleanly across all 3 icons (`washCurve`, `dryHatch`, `expressiveBrush`).
    private var activeStrokeSlotID: String {
        if model.isBrushGalleryOpen {
            return "strokeGallery"
        }
        if model.selectedTool.isDryMedia || model.selectedTool == .watercolorDryBristle {
            return "strokeDry"
        }
        return "strokeWash"
    }

    var body: some View {
        HStack(spacing: 14) {
            // Left: 3 Lush 3D Mercury-Crystal Size Spheres (12pt, 18pt, 26pt) + 1:1 horizontal scrub
            sizeSpheresCluster

            LiquidGlassDivider(.vertical(height: 28))

            // Center: Large 3D Crystal Water Drop + Crystal Water Tumbler (W · ⌥+clic instant dry)
            waterCluster

            LiquidGlassDivider(.vertical(height: 28))

            // Right: 3 Large Sculptural Calligraphic Stroke Icons
            strokeStyleCluster
        }
        .padding(.horizontal, 22)
        .frame(height: 60)
        .liquidGlassOrganicRibbon(interactive: false)
        .overlay(OrganicRibbonMicroDroplets())
        .opacity(model.isChromeDimmedForStroke ? 0.22 : 1.0)
        .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isChromeDimmedForStroke)
    }

    // MARK: - Left Cluster: 3 Graduated 3D Mercury-Crystal Size Spheres

    private var sizeSpheresCluster: some View {
        let activeTier = model.activeBrushSizeTier

        return HStack(spacing: 10) {
            sizeSphereCell(tier: 0, diameter: 12, targetWidth: 26, activeTier: activeTier, label: StudioL10n.string("Tamaño pequeño (S)"))
            sizeSphereCell(tier: 1, diameter: 18, targetWidth: 32, activeTier: activeTier, label: StudioL10n.string("Tamaño medio (M)"))
            sizeSphereCell(tier: 2, diameter: 26, targetWidth: 40, activeTier: activeTier, label: StudioL10n.string("Tamaño grande (L)"))
        }
        .frame(width: sizeClusterWidth, height: 44)
        .contentShape(Rectangle())
        .overlay(alignment: .top) {
            scrubSizeBadge
                .fixedSize()
                .opacity(isScrubbingSize ? 1.0 : 0.0)
                .scaleEffect(isScrubbingSize || reduceMotion ? 1.0 : 0.88)
                .offset(y: isScrubbingSize || reduceMotion ? -42 : -36)
                .animation(
                    reduceMotion ? nil : LiquidGlassMotion.sliderSwell,
                    value: isScrubbingSize
                )
                .allowsHitTesting(false)
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .updating($isScrubbingSize) { value, state, _ in
                    if abs(value.translation.width) >= 5 {
                        state = true
                    }
                }
                .onChanged { value in
                    guard abs(value.translation.width) >= 5 else { return }
                    let minX: CGFloat = 8
                    let maxX: CGFloat = sizeClusterWidth - 8
                    let fraction = Float(min(max((value.location.x - minX) / max(maxX - minX, 1), 0.0), 1.0))
                    let lo = model.selectedTool.minSize
                    let hi = model.selectedTool.maxSize
                    model.brushSize = lo + (hi - lo) * fraction

                    let tier = model.activeBrushSizeTier
                    let tracker = _scrubTierTracker.wrappedValue
                    if let prev = tracker.lastTier, prev != tier {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    }
                    tracker.lastTier = tier
                }
                .onEnded { value in
                    _scrubTierTracker.wrappedValue.lastTier = nil
                    guard abs(value.translation.width) < 5 else { return }
                    let tier: Int = if value.location.x < 32 {
                        0
                    } else if value.location.x < 74 {
                        1
                    } else {
                        2
                    }
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    model.selectBrushSizeTier(tier)
                }
        )
        .onChange(of: isScrubbingSize) { _, scrubbing in
            if !scrubbing {
                _scrubTierTracker.wrappedValue.lastTier = nil
            }
        }
        .help(StudioL10n.string("Tamaño del útil (\(Int(model.brushSize.rounded())) px) · clic en S/M/L o arrastra horizontalmente"))
        .accessibilityElement(children: .contain)
    }

    private func sizeSphereCell(
        tier: Int,
        diameter: CGFloat,
        targetWidth: CGFloat,
        activeTier: Int,
        label: String
    ) -> some View {
        AquaSizeSphereCell(
            diameter: diameter,
            targetWidth: targetWidth,
            isActive: activeTier == tier,
            isScrubbingSize: isScrubbingSize,
            label: label
        ) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.selectBrushSizeTier(tier)
        }
    }

    private var scrubSizeBadge: some View {
        Text("\(Int(model.brushSize.rounded())) px")
            .font(LiquidGlassTokens.Typography.monoLabel)
            .monospacedDigit()
            .foregroundStyle(.primary)
            .frame(minWidth: 46)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 10, shadowY: 3)
    }

    // MARK: - Center Cluster: 3D Crystal Water Drop & Water Tumbler (W / ⌥+clic Dry)

    private var waterCluster: some View {
        let isWaterBrush = model.selectedTool == .waterBrush && !model.stylusEraserActive
        let dark = colorScheme == .dark

        return HStack(spacing: 8) {
            ribbonIconButton(
                id: "ribbonWaterDrop",
                width: 40,
                isActive: isWaterBrush,
                help: isWaterBrush
                    ? StudioL10n.string("Volver a \(model.lastWatercolorPaintTool.name)")
                    : StudioL10n.string("Pincel de agua · alternar con último pincel"),
                accessibilityLabel: StudioL10n.string("Pincel de agua")
            ) {
                model.toggleRoundAndWaterBrush()
            } icon: { active in
                AquaDockIcon(.waterDrop, size: 28, isActive: active)
            }

            ribbonIconButton(
                id: "ribbonWaterTumbler",
                width: 40,
                isActive: false,
                help: StudioL10n.string("Vaso de agua · enjuagar útil (W) · ⌥+clic para secar capa al instante (D)"),
                accessibilityLabel: StudioL10n.string("Vaso de agua")
            ) {
                if NSEvent.modifierFlags.contains(.option) {
                    model.dryInstantly()
                } else {
                    model.rinseBrush()
                    triggerWaterRinsePulse()
                }
            } icon: { _ in
                ZStack {
                    if rinseRippleVisible {
                        // Expanding soft crystalline cyan meniscus glow + ripple ring
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        LiquidGlassTokens.aquaCeruleanLight.opacity(dark ? 0.52 : 0.48),
                                        AtelierPalette.ceruleanWet.opacity(dark ? 0.24 : 0.16),
                                        Color.clear,
                                    ],
                                    center: .center,
                                    startRadius: 2,
                                    endRadius: 18
                                )
                            )
                            .frame(width: 30, height: 30)
                            .scaleEffect(reduceMotion ? 1.06 : (rinseRippleExpanded ? 1.48 : 0.62))
                            .opacity(rinseRippleExpanded ? 0.0 : 0.85)
                            .allowsHitTesting(false)

                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(dark ? 0.92 : 0.98),
                                        LiquidGlassTokens.aquaCeruleanLight.opacity(0.95),
                                        AtelierPalette.ceruleanWet.opacity(0.72),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: rinseRippleExpanded ? 0.65 : 1.85
                            )
                            .frame(width: 24, height: 24)
                            .scaleEffect(reduceMotion ? 1.24 : (rinseRippleExpanded ? 1.84 : 0.72))
                            .opacity(rinseRippleExpanded ? 0.0 : (dark ? 0.92 : 0.88))
                            .allowsHitTesting(false)
                    }

                    AquaDockIcon(.waterTumbler, size: 28, isActive: rinseGlassBouncing)
                        .scaleEffect(rinseGlassBouncing && !reduceMotion ? 1.09 : 1.0)
                        .offset(y: rinseGlassBouncing && !reduceMotion ? -1.4 : 0)
                }
            }
        }
    }

    // MARK: - Right Cluster: 3 Large Sculptural Calligraphic Stroke Icons

    private var strokeStyleCluster: some View {
        let activeID = activeStrokeSlotID

        return HStack(spacing: 8) {
            ribbonIconButton(
                id: "strokeWash",
                width: 44,
                isActive: activeID == "strokeWash",
                usesMatchedStrokeCushion: true,
                help: StudioL10n.string("Lavado fluido · alternar Mopa y Redondo"),
                accessibilityLabel: StudioL10n.string("Lavado fluido")
            ) {
                model.selectQuickStrokeStyle(0)
            } icon: { active in
                AquaDockIcon(.washCurve, size: 32, isActive: active)
            }

            ribbonIconButton(
                id: "strokeDry",
                width: 44,
                isActive: activeID == "strokeDry",
                usesMatchedStrokeCushion: true,
                help: StudioL10n.string("Textura seca / grafito · alternar Lápiz 2B y Cerda Seca"),
                accessibilityLabel: StudioL10n.string("Textura seca o grafito")
            ) {
                model.selectQuickStrokeStyle(1)
            } icon: { active in
                AquaDockIcon(.dryHatch, size: 32, isActive: active)
            }

            ribbonIconButton(
                id: "strokeGallery",
                width: 44,
                isActive: activeID == "strokeGallery",
                usesMatchedStrokeCushion: true,
                help: StudioL10n.string("Galería de 20 útiles (B)"),
                accessibilityLabel: StudioL10n.string("Galería de 20 útiles")
            ) {
                model.selectQuickStrokeStyle(2)
            } icon: { active in
                AquaDockIcon(.expressiveBrush, size: 32, isActive: active)
            }
        }
        .animation(
            reduceMotion ? nil : LiquidGlassMotion.lensSpring,
            value: activeID
        )
    }

    // MARK: - Molten Organic Ribbon Button Cell (Luminous Glow, Zero Boxy Borders)

    private func ribbonIconButton<Icon: View>(
        id: String,
        width: CGFloat = 42,
        isActive: Bool,
        usesMatchedStrokeCushion: Bool = false,
        help: String,
        accessibilityLabel: String,
        action: @escaping () -> Void,
        @ViewBuilder icon: @escaping (Bool) -> Icon
    ) -> some View {
        AquaRibbonIconButton(
            width: width,
            isActive: isActive,
            usesMatchedStrokeCushion: usesMatchedStrokeCushion,
            strokeNamespace: strokeNamespace,
            help: help,
            accessibilityLabel: accessibilityLabel,
            action: action,
            icon: icon
        )
    }

    /// Triggers an expanding crystalline cyan meniscus ripple + gentle buoyant tumbler bounce
    /// on Water Tumbler rinse (`W`), cleanly respecting `accessibilityReduceMotion`.
    private func triggerWaterRinsePulse() {
        guard !reduceMotion else {
            rinseRippleVisible = false
            rinseRippleExpanded = false
            rinseGlassBouncing = false
            return
        }
        let generation = rinsePulseCount &+ 1
        rinsePulseCount = generation

        rinseRippleExpanded = false
        rinseRippleVisible = true
        rinseGlassBouncing = false

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, rinsePulseCount == generation else { return }

            withAnimation(.easeOut(duration: 0.44)) {
                rinseRippleExpanded = true
            }
            withAnimation(.spring(response: 0.22, dampingFraction: 0.56)) {
                rinseGlassBouncing = true
            }

            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, rinsePulseCount == generation else { return }
            withAnimation(LiquidGlassMotion.pressSpring) {
                rinseGlassBouncing = false
            }

            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled, rinsePulseCount == generation else { return }
            rinseRippleVisible = false
            rinseRippleExpanded = false
        }
    }
}

// MARK: - Isolated Per-Item Hover Leaves (Zero Sibling Canvas Re-Evaluations)

fileprivate struct AquaSizeSphereCell: View {
    let diameter: CGFloat
    let targetWidth: CGFloat
    let isActive: Bool
    let isScrubbingSize: Bool
    let label: String
    let selectAction: () -> Void

    fileprivate var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let microSwell: CGFloat = if reduceMotion {
            1.0
        } else if isScrubbingSize {
            isActive ? 1.07 : 1.02
        } else if isHovered {
            1.05
        } else {
            1.0
        }

        AquaGlassSizeSphere(diameter: diameter, isActive: isActive)
            .scaleEffect(microSwell)
            .animation(
                reduceMotion ? .none : (isScrubbingSize ? LiquidGlassMotion.sliderSwell : LiquidGlassMotion.hoverEase),
                value: microSwell
            )
            .frame(width: targetWidth, height: 44)
            .contentShape(Rectangle())
            .onHover { hovering in
                if isHovered != hovering {
                    isHovered = hovering
                }
            }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction {
                selectAction()
            }
    }
}

fileprivate struct AquaRibbonIconButton<Icon: View>: View {
    let width: CGFloat
    let isActive: Bool
    let usesMatchedStrokeCushion: Bool
    let strokeNamespace: Namespace.ID
    let help: String
    let accessibilityLabel: String
    let action: () -> Void
    @ViewBuilder let icon: (Bool) -> Icon

    fileprivate var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let dark = colorScheme == .dark

        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            if usesMatchedStrokeCushion && !reduceMotion {
                withAnimation(LiquidGlassMotion.lensSpring) {
                    action()
                }
            } else {
                action()
            }
        } label: {
            ZStack {
                if isActive {
                    if usesMatchedStrokeCushion {
                        softAquaCrystalCushion(width: width, dark: dark)
                            .matchedGeometryEffect(id: "aquaStrokeActiveCushion", in: strokeNamespace)
                    } else {
                        softAquaCrystalCushion(width: width, dark: dark)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.88)))
                    }
                }

                if isHovered {
                    Capsule(style: .continuous)
                        .fill(
                            RadialGradient(
                                colors: dark
                                    ? [Color.white.opacity(0.16), Color.white.opacity(0.04)]
                                    : [Color.white.opacity(0.54), Color.white.opacity(0.14)],
                                center: UnitPoint(x: 0.5, y: 0.32),
                                startRadius: 2,
                                endRadius: max(width * 0.6, 22)
                            )
                        )
                        .frame(width: width, height: 40)
                }

                icon(isActive)
                    .scaleEffect(isHovered && !reduceMotion ? 1.05 : 1.0)
            }
            .frame(width: width, height: 42)
            .contentShape(Capsule(style: .continuous))
            .animation(
                reduceMotion ? nil : LiquidGlassMotion.lensSpring,
                value: isActive
            )
            .animation(
                reduceMotion ? nil : LiquidGlassMotion.hoverEase,
                value: isHovered
            )
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.91))
        .onHover { hovering in
            if isHovered != hovering {
                isHovered = hovering
            }
        }
        .help(help)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func softAquaCrystalCushion(width: CGFloat, dark: Bool) -> some View {
        ZStack {
            Ellipse()
                .fill(
                    RadialGradient(
                        colors: dark
                            ? [
                                LiquidGlassTokens.Ramp.cerulean720.opacity(0.34),
                                LiquidGlassTokens.Ramp.cerulean590.opacity(0.14),
                                Color.clear,
                            ]
                            : [
                                LiquidGlassTokens.Ramp.cerulean715.opacity(0.34),
                                LiquidGlassTokens.Ramp.cerulean810.opacity(0.12),
                                Color.clear,
                            ],
                        center: .center,
                        startRadius: 2,
                        endRadius: max(width * 0.56, 22)
                    )
                )
                .frame(width: width + 6, height: 38)
                .blur(radius: 2.0)

            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: dark
                            ? [
                                Color.white.opacity(0.14),
                                LiquidGlassTokens.aquaCeruleanLight.opacity(0.16),
                                Color.clear,
                            ]
                            : [
                                Color.white.opacity(0.46),
                                LiquidGlassTokens.aquaCeruleanLight.opacity(0.20),
                                Color.clear,
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: width - 2, height: 32)
                .blur(radius: 0.9)
        }
        .allowsHitTesting(false)
    }
}
