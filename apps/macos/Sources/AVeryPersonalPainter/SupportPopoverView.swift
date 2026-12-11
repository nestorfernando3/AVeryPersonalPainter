import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Liquid Glass Support & Physics Popover exposing all 4 curated Display P3 cotton papers
/// (untouched color-faithful swatches), live paper warmth lens slider, pre-wetting, collapsible
/// crystal gravity/tilt spirit level, drying pause, moisture map, and sheet formats.
struct SupportPopoverView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
    }

    private var canvasPresetPickerBinding: Binding<CanvasPresetChoice> {
        Binding(
            get: { model.canvasPreset },
            set: { requested in
                guard requested != model.canvasPreset else { return }
                model.isSupportPopoverOpen = false
                model.requestCanvasPresetChange(requested)
            }
        )
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            popoverContent
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.vertical, showsIndicators: false) {
                popoverContent
            }
            .frame(maxHeight: 560)
        }
        .frame(width: 288)
        .frame(maxHeight: 560)
        .liquidGlassPopoverSurface()
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 10.5) {
            Text(StudioL10n.string("SOPORTE Y FÍSICA"))
                .font(LiquidGlassTokens.Typography.sectionHeader)
                .tracking(0.8)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 5.5) {
                Text(StudioL10n.string("Papel de algodón"))
                    .font(LiquidGlassTokens.Typography.labelSemibold)

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 6.5),
                        GridItem(.flexible(), spacing: 6.5),
                    ],
                    spacing: 6.5
                ) {
                    ForEach(SupportKindChoice.allCases) { kind in
                        paperCard(kind)
                    }
                }
            }

            AtelierSlider(
                title: StudioL10n.string("Calidez del papel"),
                valueText: "\(Int((model.supportWarmth * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.supportWarmth) },
                    set: { model.setSupportWarmth(Float($0)) }
                ),
                range: 0.0...1.0,
                style: .warmth
            )

            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.wetEntireSupport()
            } label: {
                let waterTint = LiquidGlassTokens.Palette.wetActive(for: colorScheme, contrast: colorSchemeContrast)
                HStack(spacing: 6.5) {
                    Image(systemName: "humidity.fill")
                        .font(LiquidGlassTokens.Typography.iconSmall)
                        .foregroundStyle(waterTint)
                    Text(StudioL10n.string("Humedecer todo el soporte"))
                        .font(LiquidGlassTokens.Typography.labelMedium)
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .liquidGlassCard(cornerRadius: 10, isSelected: false, accent: waterTint)
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.97))

            LiquidGlassDivider(.horizontal)

            VStack(alignment: .leading, spacing: 6) {
                let degrees = Int(model.gravityAngleDegrees.rounded())
                Button {
                    if reduceMotion {
                        model.isGravityExpanded.toggle()
                    } else {
                        withAnimation(LiquidGlassMotion.lensSpring) {
                            model.isGravityExpanded.toggle()
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "level")
                            .font(LiquidGlassTokens.Typography.compactMedium)
                            .foregroundStyle(.secondary)
                        Text(StudioL10n.string("Nivel de inclinación / gravedad"))
                            .font(LiquidGlassTokens.Typography.labelMedium)
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(verbatim: "\(degrees)°")
                            .font(LiquidGlassTokens.Typography.monoBadge)
                            .monospacedDigit()
                            .foregroundStyle(model.gravityAngleDegrees > 1.0 ? accentForeground : .secondary)
                        Image(systemName: model.isGravityExpanded ? "chevron.up" : "chevron.down")
                            .font(LiquidGlassTokens.Typography.tinySemibold)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StudioL10n.string("Nivel de inclinación y gravedad"))
                .accessibilityValue(
                    model.isGravityExpanded
                        ? StudioL10n.string("\(degrees) grados, expandido")
                        : StudioL10n.string("\(degrees) grados, contraído")
                )

                if model.isGravityExpanded {
                    GravityLevelView(model: model)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }
            }

            LiquidGlassDivider(.horizontal)

            VStack(alignment: .leading, spacing: 7) {
                AquaGlassToggle(
                    StudioL10n.string("Pausar secado"),
                    systemImage: "pause.circle",
                    isOn: $model.dryingPaused,
                    help: StudioL10n.string("Congela la evaporación del agua en el soporte")
                )

                AquaGlassToggle(
                    StudioL10n.string("Mapa de humedad"),
                    systemImage: "drop.halffull",
                    isOn: $model.renderMoistureMap,
                    help: StudioL10n.string("Visualiza la distribución de agua húmeda sobre el algodón")
                )
            }

            LiquidGlassDivider(.horizontal)

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(StudioL10n.string("Formato del pliego"))
                        .font(LiquidGlassTokens.Typography.labelSemibold)
                    Spacer()
                    Text(model.canvasPreset.detailLabel)
                        .font(LiquidGlassTokens.Typography.monoCaption)
                        .foregroundStyle(.secondary)
                }

                Picker(StudioL10n.string("Formato del pliego"), selection: canvasPresetPickerBinding) {
                    ForEach(CanvasPresetChoice.allCases) { preset in
                        Text("\(preset.label) (\(preset.detailLabel))").tag(preset)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel(StudioL10n.string("Formato del pliego"))
                .accessibilityHint(StudioL10n.string("Elegir otro formato solicita confirmación para crear un pliego nuevo"))

                Text(StudioL10n.string("Cambiar el formato crea un pliego nuevo previa confirmación."))
                    .font(LiquidGlassTokens.Typography.tiny)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(13)
    }

    private func paperCard(_ kind: SupportKindChoice) -> some View {
        let selected = model.supportKind == kind
        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.setSupport(kind: kind)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    CottonPaperSwatchView(
                        kind: kind,
                        warmth: selected ? model.supportWarmth : kind.defaultWarmth,
                        cornerRadius: 7
                    )
                    .frame(height: 44)

                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(LiquidGlassTokens.Typography.iconCompact)
                            .foregroundStyle(accentForeground)
                            .background(
                                Circle()
                                    .fill(
                                        colorScheme == .dark
                                            ? Color.black.opacity(0.75)
                                            : Color.white.opacity(0.92)
                                    )
                                    .padding(1.5)
                            )
                            .padding(5)
                    }
                }

                Text(kind.label)
                    .font(LiquidGlassTokens.Typography.compactSemibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(kind.caption)
                    .font(LiquidGlassTokens.Typography.nano)
                    .foregroundStyle((selected && colorScheme == .dark) ? Color.primary.opacity(0.78) : Color.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlassCard(cornerRadius: 12, isSelected: selected, accent: accentForeground)
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.965))
        .accessibilityLabel("\(kind.label), \(kind.caption)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
