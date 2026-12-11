import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Liquid Glass Support & Physics Popover exposing all 4 curated Display P3 cotton papers
/// (untouched color-faithful swatches), live paper warmth lens slider, pre-wetting, collapsible
/// crystal gravity/tilt spirit level, drying pause, moisture map, and sheet formats.
struct SupportPopoverView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme)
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
            Text("SOPORTE Y FÍSICA")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)

            // 4 Curated Cotton Papers (Display P3 texture swatches untouched by glass tint)
            VStack(alignment: .leading, spacing: 5.5) {
                Text("Papel de algodón")
                    .font(.system(size: 11, weight: .semibold))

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

            // Live paper warmth refractive lens slider
            AtelierSlider(
                title: "Calidez del papel",
                valueText: "\(Int((model.supportWarmth * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.supportWarmth) },
                    set: { model.setSupportWarmth(Float($0)) }
                ),
                range: 0.0...1.0,
                style: .warmth
            )

            // Pre-wet whole sheet
            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.wetEntireSupport()
            } label: {
                let waterTint = colorScheme == .dark ? accentForeground : AtelierPalette.ceruleanWet
                HStack(spacing: 6.5) {
                    Image(systemName: "humidity.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(waterTint)
                    Text("Humedecer todo el soporte")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .liquidGlassCard(cornerRadius: 10, isSelected: false, accent: waterTint)
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.97))

            LiquidGlassDivider(.horizontal)

            // Collapsible circular crystal spirit-level Gravity/Tilt micro-control
            VStack(alignment: .leading, spacing: 6) {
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
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text("Nivel de inclinación / gravedad")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("\(Int(model.gravityAngleDegrees.rounded()))°")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(model.gravityAngleDegrees > 1.0 ? accentForeground : .secondary)
                        Image(systemName: model.isGravityExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Nivel de inclinación y gravedad")
                .accessibilityValue("\(Int(model.gravityAngleDegrees.rounded())) grados, \(model.isGravityExpanded ? "expandido" : "contraído")")

                if model.isGravityExpanded {
                    GravityLevelView(model: model)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }
            }

            LiquidGlassDivider(.horizontal)

            // Sculpted crystal AquaGlass physics toggles
            VStack(alignment: .leading, spacing: 7) {
                AquaGlassToggle(
                    "Pausar secado",
                    systemImage: "pause.circle",
                    isOn: $model.dryingPaused,
                    help: "Congela la evaporación del agua en el soporte"
                )

                AquaGlassToggle(
                    "Mapa de humedad",
                    systemImage: "drop.halffull",
                    isOn: $model.renderMoistureMap,
                    help: "Visualiza la distribución de agua húmeda sobre el algodón"
                )
            }

            LiquidGlassDivider(.horizontal)

            // Sheet format selector (non-destructive: stages confirmation before creating a new sheet)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Formato del pliego")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text(model.canvasPreset.detailLabel)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Picker("Formato del pliego", selection: canvasPresetPickerBinding) {
                    ForEach(CanvasPresetChoice.allCases) { preset in
                        Text("\(preset.label) (\(preset.detailLabel))").tag(preset)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("Formato del pliego")
                .accessibilityHint("Elegir otro formato solicita confirmación para crear un pliego nuevo")

                Text("Cambiar el formato crea un pliego nuevo previa confirmación.")
                    .font(.system(size: 9))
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
                    // Pure Display P3 cotton paper texture swatch
                    CottonPaperSwatchView(
                        kind: kind,
                        warmth: selected ? model.supportWarmth : kind.defaultWarmth,
                        cornerRadius: 7
                    )
                    .frame(height: 44)

                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(accentForeground)
                            .background(
                                Circle()
                                    .fill(
                                        colorScheme == .dark
                                            ? Color(.displayP3, red: 0.10, green: 0.10, blue: 0.11, opacity: 0.88)
                                            : Color.white.opacity(0.92)
                                    )
                                    .padding(1.5)
                            )
                            .padding(5)
                    }
                }

                Text(kind.label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(kind.caption)
                    .font(.system(size: 8.5))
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
