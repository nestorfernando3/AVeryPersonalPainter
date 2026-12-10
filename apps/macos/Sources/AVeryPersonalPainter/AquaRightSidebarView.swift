import AVeryPersonalPainterCore
import AppKit
import SwiftUI

// MARK: - AQUA • Atelier Full-Height Liquid Glass Right Sidebar

/// Full-height luminous frosted Liquid Glass studio sidebar (`274 pt`) matching the AQUA • Atelier
/// composition in both *Claro piedra* (Light) and *Oscuro neutro* (Dark):
/// - Top: Sculpted crystal 3D `AquaKidneyPaletteView` + pure Display P3 active pigment caption
/// - Middle: 4 tactile water-droplet `AtelierSlider`s (`Flujo de agua`, `Dilución de pigmento`,
///   `Humedad del papel (%HR)`, `Velocidad de secado`)
/// - Bottom: Nested frosted rounded glass card «FÍSICA DEL ESTUDIO» housing `Granulación`,
///   graduated rising triangular ramp `Inclinación del lienzo` (+ 360° spirit-level popover),
///   `Floración de pigmento`, `Flujo húmedo sobre húmedo`, and `Fricción pincel seco`.
struct AquaRightSidebarView: View {
    @Bindable var model: StudioModel
    var onRight: Bool = true
    var maxAvailableHeight: CGFloat = 860

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var _isGravityPopoverOpen = SwiftUI.State<Bool>(initialValue: false)
    private var _isDynamicsPopoverOpen = SwiftUI.State<Bool>(initialValue: false)

    private var isGravityPopoverOpen: Bool {
        get { _isGravityPopoverOpen.wrappedValue }
        nonmutating set { _isGravityPopoverOpen.wrappedValue = newValue }
    }

    private var isDynamicsPopoverOpen: Bool {
        get { _isDynamicsPopoverOpen.wrappedValue }
        nonmutating set { _isDynamicsPopoverOpen.wrappedValue = newValue }
    }

    init(
        model: StudioModel,
        onRight: Bool = true,
        maxAvailableHeight: CGFloat = 860
    ) {
        self.model = model
        self.onRight = onRight
        self.maxAvailableHeight = maxAvailableHeight
    }

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased
    }

    private var isToolModified: Bool {
        model.isToolModifiedFromDefault(model.selectedTool)
    }

    private var isGravityActive: Bool {
        model.gravityAngleDegrees >= 1.0
    }

    private var verticalInset: CGFloat {
        maxAvailableHeight < 820 ? 12 : 16
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            sidebarContent(expandFlexibleAir: true)
                .frame(maxHeight: .infinity, alignment: .top)

            ScrollView(.vertical, showsIndicators: false) {
                sidebarContent(expandFlexibleAir: false)
            }
        }
        .frame(width: 274)
        .frame(maxHeight: .infinity)
        .liquidGlassSidebarPanel(onRight: onRight)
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

    // MARK: - Sidebar Vertical Composition

    private func sidebarContent(expandFlexibleAir: Bool) -> some View {
        VStack(alignment: .center, spacing: 0) {
            // Top Section: Sculpted Crystal Kidney Palette + Active Pigment Caption
            AquaKidneyPaletteView(model: model)
                .frame(maxWidth: .infinity)

            if expandFlexibleAir {
                Spacer(minLength: 12)
                    .frame(maxHeight: 22)
            } else {
                Spacer()
                    .frame(height: 12)
            }

            // Middle Section: 4 Water-Droplet Crystal Sliders
            primaryWaterSlidersSection

            if expandFlexibleAir {
                Spacer(minLength: 12)
                    .frame(maxHeight: 28)
            } else {
                Spacer()
                    .frame(height: 13)
            }

            // Bottom Section: Nested Rounded Glass Card «FÍSICA DEL ESTUDIO»
            studioPhysicsCard
        }
        .padding(.horizontal, 14)
        .padding(.top, verticalInset)
        .padding(.bottom, verticalInset)
    }

    // MARK: - Middle Section: 4 Water-Droplet Sliders

    private var primaryWaterSlidersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            AtelierSlider(
                title: "Flujo de agua",
                valueText: "\(Int((model.brushWater * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.brushWater) },
                    set: { model.brushWater = Float($0) }
                ),
                range: 0.0...1.0,
                style: .water,
                isDisabled: !model.selectedTool.usesWater,
                thumbStyle: .waterDroplet
            )

            AtelierSlider(
                title: "Dilución de pigmento",
                valueText: "\(Int((model.brushLoad * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.brushLoad) },
                    set: { model.brushLoad = Float($0) }
                ),
                range: 0.0...1.0,
                style: .pigment(model.activeDisplayRecipeColor),
                isDisabled: !model.selectedTool.usesPigmentLoad,
                thumbStyle: .waterDroplet
            )

            AtelierSlider(
                title: "Humedad del papel (%HR)",
                valueText: "\(Int((model.paperHumidity * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.paperHumidity) },
                    set: { model.paperHumidity = Float($0) }
                ),
                range: 0.0...1.0,
                style: .water,
                isDisabled: false,
                thumbStyle: .waterDroplet,
                onEditingChanged: { editing in
                    if !editing {
                        model.commitPaperHumidity(model.paperHumidity)
                    }
                }
            )

            AtelierSlider(
                title: "Velocidad de secado",
                valueText: String(format: "%.1f×", model.dryingSpeed),
                value: Binding(
                    get: { Double(model.dryingSpeed) },
                    set: { model.dryingSpeed = Float($0) }
                ),
                range: 0.4...2.5,
                style: .water,
                isDisabled: false,
                thumbStyle: .waterDroplet
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Bottom Section: Nested Rounded Glass Card «FÍSICA DEL ESTUDIO»

    private var studioPhysicsCard: some View {
        VStack(alignment: .leading, spacing: 8.5) {
            studioPhysicsHeader

            LiquidGlassDivider(.horizontal)

            AtelierSlider(
                title: "Granulación",
                valueText: "\(Int((model.brushDynamics.granulationBoost * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.brushDynamics.granulationBoost) },
                    set: { model.brushDynamics.granulationBoost = Float($0) }
                ),
                range: 0.0...1.0,
                style: .water,
                isDisabled: false,
                thumbStyle: .waterDroplet
            )

            AtelierRampSlider(
                title: "Inclinación del lienzo",
                valueText: "\(Int(model.gravityAngleDegrees.rounded()))°",
                value: Binding(
                    get: { Double(model.gravityTiltFraction) },
                    set: { model.setGravityTiltFraction(Float($0)) }
                ),
                range: 0.0...1.0,
                isDisabled: false
            )

            AtelierSlider(
                title: "Floración de pigmento",
                valueText: "\(Int((model.brushDynamics.flow * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.brushDynamics.flow) },
                    set: { model.brushDynamics.flow = Float($0) }
                ),
                range: 0.10...1.0,
                style: .water,
                isDisabled: false,
                thumbStyle: .waterDroplet
            )

            VStack(alignment: .leading, spacing: 7.5) {
                AquaGlassToggle(
                    "Flujo húmedo sobre húmedo",
                    isOn: $model.wetOnWetFlowEnabled,
                    help: "Mantiene el agua activa sin evaporarse para mezclas húmedo sobre húmedo"
                )

                AquaGlassToggle(
                    "Fricción pincel seco",
                    isOn: $model.dryBrushFrictionEnabled,
                    help: "Aumenta la fricción sobre el grano del algodón para trazos de pincel seco"
                )
            }
            .padding(.top, 1.5)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlassCard(cornerRadius: 17)
    }

    private var studioPhysicsHeader: some View {
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme)
        let gravityHighlighted = isGravityPopoverOpen || isGravityActive
        let dynamicsHighlighted = isDynamicsPopoverOpen || isToolModified

        return HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text("FÍSICA DEL ESTUDIO")
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("Otras configuraciones")
                    .font(.system(size: 9, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            // Discreet 360° spirit-level directional tilt popover button
            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                if !isGravityPopoverOpen {
                    isDynamicsPopoverOpen = false
                }
                isGravityPopoverOpen.toggle()
            } label: {
                headerIconBadge(
                    systemName: "level",
                    isHighlighted: gravityHighlighted,
                    accent: accent,
                    showModifiedDot: false
                )
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
            .popover(isPresented: _isGravityPopoverOpen.projectedValue, arrowEdge: onRight ? .leading : .trailing) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("INCLINACIÓN Y GRAVEDAD 360°")
                        .font(.system(size: 9.5, weight: .semibold))
                        .tracking(0.7)
                        .foregroundStyle(.secondary)

                    GravityLevelView(model: model)
                }
                .padding(13)
                .frame(width: 248)
                .liquidGlassPopoverSurface()
            }
            .help("Nivel esférico 360° de inclinación y gravedad del soporte")
            .accessibilityLabel("Nivel de inclinación 360 grados")

            // Discreet brush dynamics / pressure curve local popover anchored beside the right sidebar
            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                if !isDynamicsPopoverOpen {
                    isGravityPopoverOpen = false
                    model.isBrushDynamicsPopoverOpen = false
                }
                isDynamicsPopoverOpen.toggle()
            } label: {
                headerIconBadge(
                    systemName: "slider.vertical.3",
                    isHighlighted: dynamicsHighlighted,
                    accent: accent,
                    showModifiedDot: isToolModified
                )
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
            .popover(isPresented: _isDynamicsPopoverOpen.projectedValue, arrowEdge: onRight ? .leading : .trailing) {
                BrushDynamicsPopoverView(model: model)
            }
            .help("Dinámica avanzada y curva de presión del útil")
            .accessibilityLabel("Dinámica del útil")
        }
    }

    private func headerIconBadge(
        systemName: String,
        isHighlighted: Bool,
        accent: Color,
        showModifiedDot: Bool
    ) -> some View {
        ZStack(alignment: .topTrailing) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isHighlighted ? accent : .secondary)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(
                            LiquidGlassTokens.innerCardFill(
                                for: colorScheme,
                                isSelected: isHighlighted,
                                accent: accent,
                                reduceTransparency: reduceTransparency
                            )
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            LiquidGlassTokens.bezelRim(
                                for: colorScheme,
                                accent: accent,
                                isSelected: isHighlighted,
                                highContrast: increaseContrast
                            ),
                            lineWidth: isHighlighted ? 0.95 : 0.7
                        )
                )

            if showModifiedDot {
                Circle()
                    .fill(accent)
                    .frame(width: 5, height: 5)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                colorScheme == .dark ? Color.black.opacity(0.65) : Color.white.opacity(0.95),
                                lineWidth: 0.8
                            )
                    )
                    .offset(x: 0.5, y: -0.5)
            }
        }
        .contentShape(Circle())
    }
}
