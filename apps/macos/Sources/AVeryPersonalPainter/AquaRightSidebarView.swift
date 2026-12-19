import AVeryPersonalPainterCore
import AppKit
import SwiftUI

// MARK: - AQUA • Atelier Full-Height Liquid Glass Right Sidebar

/// Full-height luminous frosted Liquid Glass studio sidebar (`274 pt`) matching the AQUA • Atelier
/// composition in both *Claro piedra* (Light) and *Oscuro neutro* (Dark):
/// - Top: Crystal-clear transparent `AquaKidneyPaletteView` (hover-only floating pigment/palette pill)
/// - Middle: 4 unified icy-aqua water-droplet `AtelierSlider`s (`Flujo de agua`, `Dilución de pigmento`,
///   `Humedad del papel (%HR)`, `Velocidad de secado`) with hover/drag-only numeric readouts
/// - Bottom: Nested elevated frosted-glass card «FÍSICA DEL ESTUDIO» with clean header (hover-only
///   ghost dynamics trigger) and 5 compact single-line horizontal controls (`Granulación`, rising
///   triangular ramp `Inclinación del lienzo` with title-tap 360° gravity popover, `Floración de pigmento`,
///   `Flujo húmedo sobre húmedo`, and `Fricción pincel seco`).
struct AquaRightSidebarView: View {
    @Bindable var model: StudioModel
    var onRight: Bool = true
    var maxAvailableHeight: CGFloat = 860
    private let paletteNamespace: Namespace.ID?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var _isGravityPopoverOpen = SwiftUI.State<Bool>(initialValue: false)
    private var _isDynamicsPopoverOpen = SwiftUI.State<Bool>(initialValue: false)
    private var _isHoveringCard = SwiftUI.State<Bool>(initialValue: false)
    @FocusState private var isDynamicsTriggerFocused: Bool

    private var isGravityPopoverOpen: Bool {
        get { _isGravityPopoverOpen.wrappedValue }
        nonmutating set { _isGravityPopoverOpen.wrappedValue = newValue }
    }

    private var isDynamicsPopoverOpen: Bool {
        get { _isDynamicsPopoverOpen.wrappedValue }
        nonmutating set { _isDynamicsPopoverOpen.wrappedValue = newValue }
    }

    private var isHoveringCard: Bool {
        get { _isHoveringCard.wrappedValue }
        nonmutating set { _isHoveringCard.wrappedValue = newValue }
    }

    init(
        model: StudioModel,
        onRight: Bool = true,
        maxAvailableHeight: CGFloat = 860,
        paletteNamespace: Namespace.ID? = nil
    ) {
        self.model = model
        self.onRight = onRight
        self.maxAvailableHeight = maxAvailableHeight
        self.paletteNamespace = paletteNamespace
    }

    private var isToolModified: Bool {
        model.isToolModifiedFromDefault(model.selectedTool)
    }

    private var kidneyMetrics: AquaKidneyPaletteLayout.Metrics {
        AquaKidneyPaletteLayout.metrics(
            onRight: onRight,
            maxAvailableHeight: maxAvailableHeight,
            isPaletteUnfolded: model.isPaletteUnfolded,
            isBrushGalleryOpen: model.isBrushGalleryOpen
        )
    }

    private var topBasePadding: CGFloat {
        kidneyMetrics.topPadding
    }

    private var bottomBasePadding: CGFloat {
        maxAvailableHeight < 800 ? 14 : 18
    }

    var body: some View {
        let km = kidneyMetrics
        let reservedHeaderHeight = km.topPadding + km.reservedContentHeight + (maxAvailableHeight < 780 ? 12 : 16)
        let lowerHeight = max(maxAvailableHeight - reservedHeaderHeight, 220)

        VStack(alignment: .center, spacing: 0) {
            // Top visual reservation beneath the cantilevered breakout `AquaKidneyPaletteView`
            // (which renders in an unclipped layer above the sidebar glass seam in `StudioView`).
            Color.clear
                .frame(height: reservedHeaderHeight)
                .allowsHitTesting(false)

            // Lower Controls: 4 Water-Droplet Sliders + «FÍSICA DEL ESTUDIO» card
            ScrollView(.vertical, showsIndicators: false) {
                lowerSidebarContent(expandFlexibleAir: maxAvailableHeight >= 800)
                    .frame(minHeight: lowerHeight, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: AquaKidneyPaletteLayout.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .liquidGlassSidebarPanel(
            onRight: onRight,
            seamCutoutRange: km.isBreakout
                ? (km.topPadding + 8)...(km.topPadding + km.plateHeight - 6)
                : nil
        )
        .animation(reduceMotion ? nil : LiquidGlassMotion.morphSpring, value: km.reservedContentHeight)
        .onChange(of: model.isActivelyPainting) { _, painting in
            if painting {
                if isGravityPopoverOpen {
                    isGravityPopoverOpen = false
                }
                if isDynamicsPopoverOpen {
                    isDynamicsPopoverOpen = false
                }
            }
        }
    }

    // MARK: - Sidebar Vertical Composition (Below Breakout Kidney Palette)

    private func lowerSidebarContent(expandFlexibleAir: Bool) -> some View {
        VStack(alignment: .center, spacing: 0) {
            if expandFlexibleAir {
                Spacer(minLength: 4)
                    .frame(maxHeight: 24)
            }

            // Middle Section: 4 Unified Icy-Aqua Water-Droplet Sliders
            primaryWaterSlidersSection

            if expandFlexibleAir {
                Spacer(minLength: 16)
                    .frame(maxHeight: 46)
            } else {
                Spacer()
                    .frame(height: 14)
            }

            // Bottom Section: Nested Elevated Frosted-Glass Card «FÍSICA DEL ESTUDIO»
            studioPhysicsCard
        }
        .padding(.horizontal, 14)
        .padding(.bottom, bottomBasePadding)
    }

    // MARK: - Middle Section: 4 Unified Water-Droplet Sliders

    private var primaryWaterSlidersSection: some View {
        VStack(alignment: .leading, spacing: 17) {
            AtelierSlider(
                title: StudioL10n.string("Flujo de agua"),
                valueText: "\(Int((model.brushWater * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.brushWater) },
                    set: { model.brushWater = Float($0) }
                ),
                range: 0.0...1.0,
                style: .water,
                isDisabled: !model.selectedTool.usesWater,
                thumbStyle: .waterDroplet,
                showValueReadoutOnHoverOnly: true
            )

            AtelierSlider(
                title: StudioL10n.string("Dilución de pigmento"),
                valueText: "\(Int((model.brushLoad * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.brushLoad) },
                    set: { model.brushLoad = Float($0) }
                ),
                range: 0.0...1.0,
                style: .water,
                isDisabled: !model.selectedTool.usesPigmentLoad,
                thumbStyle: .waterDroplet,
                showValueReadoutOnHoverOnly: true
            )

            AtelierSlider(
                title: StudioL10n.string("Humedad del papel (%HR)"),
                valueText: "\(Int((model.paperHumidity * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.paperHumidity) },
                    set: { model.paperHumidity = Float($0) }
                ),
                range: 0.0...1.0,
                style: .water,
                isDisabled: false,
                thumbStyle: .waterDroplet,
                showValueReadoutOnHoverOnly: true,
                onEditingChanged: { editing in
                    if !editing {
                        model.commitPaperHumidity(model.paperHumidity)
                    }
                }
            )

            AtelierSlider(
                title: StudioL10n.string("Velocidad de secado"),
                valueText: "\(model.dryingSpeed.formatted(.number.precision(.fractionLength(1))))×",
                value: Binding(
                    get: { Double(model.dryingSpeed) },
                    set: { model.dryingSpeed = Float($0) }
                ),
                range: 0.4...2.5,
                style: .water,
                isDisabled: false,
                thumbStyle: .waterDroplet,
                showValueReadoutOnHoverOnly: true,
                detentValue: 1.0
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Bottom Section: Nested Elevated Frosted-Glass Card «FÍSICA DEL ESTUDIO»

    private var studioPhysicsCard: some View {
        VStack(alignment: .leading, spacing: 10.5) {
            studioPhysicsHeader

            LiquidGlassDivider(.horizontal)

            // 1. Granulación (compact single-line horizontal row)
            AtelierSlider(
                title: StudioL10n.string("Granulación"),
                valueText: "\(Int((model.brushDynamics.granulationBoost * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.brushDynamics.granulationBoost) },
                    set: { model.brushDynamics.granulationBoost = Float($0) }
                ),
                range: 0.0...1.0,
                style: .water,
                isDisabled: false,
                thumbStyle: .waterDroplet,
                compactInline: true,
                showValueReadoutOnHoverOnly: true
            )
            .frame(maxWidth: .infinity)

            // 2. Inclinación del lienzo (compact single-line rising triangle ramp + title-tap 360° popover)
            AtelierRampSlider(
                title: StudioL10n.string("Inclinación del lienzo"),
                valueText: "\(Int(model.gravityAngleDegrees.rounded()))°",
                value: Binding(
                    get: { Double(model.gravityTiltFraction) },
                    set: { model.setGravityTiltFraction(Float($0)) }
                ),
                range: 0.0...1.0,
                isDisabled: false,
                compactInline: true,
                showValueReadoutOnHoverOnly: true,
                onTitleTap: {
                    if !isGravityPopoverOpen {
                        isDynamicsPopoverOpen = false
                    }
                    isGravityPopoverOpen.toggle()
                }
            )
            .popover(isPresented: _isGravityPopoverOpen.projectedValue, arrowEdge: onRight ? .leading : .trailing) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(StudioL10n.string("INCLINACIÓN Y GRAVEDAD 360°"))
                        .font(LiquidGlassTokens.Typography.microSemibold)
                        .tracking(0.7)
                        .foregroundStyle(.secondary)

                    GravityLevelView(model: model)
                }
                .padding(13)
                .frame(width: 248)
                .liquidGlassPopoverSurface()
            }
            .help(StudioL10n.string("Arrastra la rampa o pulsa el título para abrir el nivel esférico 360°"))
            .frame(maxWidth: .infinity)

            // 3. Floración de pigmento (compact single-line horizontal row)
            AtelierSlider(
                title: StudioL10n.string("Floración de pigmento"),
                valueText: "\(Int((model.brushDynamics.flow * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.brushDynamics.flow) },
                    set: { model.brushDynamics.flow = Float($0) }
                ),
                range: 0.10...1.0,
                style: .water,
                isDisabled: false,
                thumbStyle: .waterDroplet,
                compactInline: true,
                showValueReadoutOnHoverOnly: true
            )
            .frame(maxWidth: .infinity)

            // 4. Flujo húmedo sobre húmedo (compact single-line glass pill toggle)
            AquaGlassToggle(
                StudioL10n.string("Flujo húmedo sobre húmedo"),
                isOn: $model.wetOnWetFlowEnabled,
                help: StudioL10n.string("Mantiene el agua activa sin evaporarse para mezclas húmedo sobre húmedo")
            )
            .frame(maxWidth: .infinity)

            // 5. Fricción pincel seco (compact single-line glass pill toggle)
            AquaGlassToggle(
                StudioL10n.string("Fricción pincel seco"),
                isOn: $model.dryBrushFrictionEnabled,
                help: StudioL10n.string("Aumenta la fricción sobre el grano del algodón para trazos de pincel seco")
            )
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 11.5)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlassCard(cornerRadius: 17)
        .onHover { hovering in
            if reduceMotion {
                isHoveringCard = hovering
            } else {
                withAnimation(LiquidGlassMotion.hoverEase) {
                    isHoveringCard = hovering
                }
            }
        }
    }

    private var studioPhysicsHeader: some View {
        let showGhostTrigger = isHoveringCard || isDynamicsPopoverOpen || isDynamicsTriggerFocused

        return HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(StudioL10n.string("FÍSICA DEL ESTUDIO"))
                    .font(LiquidGlassTokens.Typography.compactSemibold)
                    .tracking(0.5)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(StudioL10n.string("Otras configuraciones"))
                    .font(LiquidGlassTokens.Typography.tiny)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            // Ultra-discreet neutral ghost trigger for local Brush Dynamics popover:
            // 100% hidden at rest so the resting FÍSICA DEL ESTUDIO card stays pristine;
            // reveals cleanly (with its modified dot if applicable) on card hover, keyboard focus, or while open.
            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                if !isDynamicsPopoverOpen {
                    isGravityPopoverOpen = false
                    model.isBrushDynamicsPopoverOpen = false
                }
                isDynamicsPopoverOpen.toggle()
            } label: {
                ZStack {
                    if isDynamicsPopoverOpen {
                        Circle()
                            .fill(colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.06))
                            .frame(width: 22, height: 22)
                    }

                    Image(systemName: "slider.vertical.3")
                        .font(LiquidGlassTokens.Typography.compactMedium)
                        .foregroundStyle(isDynamicsPopoverOpen ? .primary : .secondary)
                        .opacity(0.72)

                    if isToolModified {
                        Circle()
                            .fill(
                                colorScheme == .dark
                                    ? Color.white.opacity(0.68)
                                    : Color.primary.opacity(0.50)
                            )
                            .frame(width: 4, height: 4)
                            .offset(x: 7.5, y: -7.5)
                    }
                }
                .opacity(showGhostTrigger ? 1.0 : 0.001)
                .frame(width: 22, height: 22)
                .atelierHitTarget()
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
            .focused($isDynamicsTriggerFocused)
            .animation(reduceMotion ? .none : LiquidGlassMotion.hoverEase, value: showGhostTrigger)
            .popover(isPresented: _isDynamicsPopoverOpen.projectedValue, arrowEdge: onRight ? .leading : .trailing) {
                BrushDynamicsPopoverView(model: model)
            }
            .help(StudioL10n.string("Dinámica avanzada y curva de presión del útil"))
            .accessibilityLabel(StudioL10n.string("Dinámica del útil"))
        }
    }
}
