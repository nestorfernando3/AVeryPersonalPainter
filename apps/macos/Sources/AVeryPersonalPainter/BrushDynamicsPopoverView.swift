import AVeryPersonalPainterCore
import SwiftUI

/// Compact Brush Dynamics Popover anchored directly on the active brush card in the Studio Rail:
/// exposes tactile `AtelierSlider`s for Opacity/Body, Flow, Extra Granulation, Spacing, and Scatter
/// plus quick Pressure Curve presets and a 1-click Reset Dynamics button.
struct BrushDynamicsPopoverView: View {
    @Bindable var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("DINÁMICA DEL ÚTIL")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.85)
                        .foregroundStyle(.secondary)
                    Text(model.selectedTool.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: model.selectedTool.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 26, height: 26)
                    .background(Color.accentColor.opacity(0.14), in: Circle())
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                AtelierSlider(
                    title: "Opacidad / Cuerpo",
                    valueText: "\(Int((model.brushDynamics.opacity * 100.0).rounded()))%",
                    value: Binding(
                        get: { Double(model.brushDynamics.opacity) },
                        set: { model.brushDynamics.opacity = Float($0) }
                    ),
                    range: 0.05...1.0,
                    style: .ink
                )

                AtelierSlider(
                    title: "Flujo",
                    valueText: "\(Int((model.brushDynamics.flow * 100.0).rounded()))%",
                    value: Binding(
                        get: { Double(model.brushDynamics.flow) },
                        set: { model.brushDynamics.flow = Float($0) }
                    ),
                    range: 0.10...1.0,
                    style: .water
                )

                AtelierSlider(
                    title: "Granulación extra",
                    valueText: "\(Int((model.brushDynamics.granulationBoost * 100.0).rounded()))%",
                    value: Binding(
                        get: { Double(model.brushDynamics.granulationBoost) },
                        set: { model.brushDynamics.granulationBoost = Float($0) }
                    ),
                    range: 0.0...1.0,
                    style: .pigment(model.activeDisplayRecipeColor)
                )

                AtelierSlider(
                    title: "Espaciado",
                    valueText: String(format: "%.2f×", model.brushDynamics.spacingScale),
                    value: Binding(
                        get: { Double(model.brushDynamics.spacingScale) },
                        set: { model.brushDynamics.spacingScale = Float($0) }
                    ),
                    range: 0.40...2.50,
                    style: .ink
                )

                AtelierSlider(
                    title: "Dispersión",
                    valueText: "\(Int((model.brushDynamics.jitter * 100.0).rounded()))%",
                    value: Binding(
                        get: { Double(model.brushDynamics.jitter) },
                        set: { model.brushDynamics.jitter = Float($0) }
                    ),
                    range: 0.0...1.0,
                    style: .ink
                )
            }

            Divider()

            // Quick Pressure Curve selector
            VStack(alignment: .leading, spacing: 6) {
                Text("Curva de presión")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)

                HStack(spacing: 5) {
                    ForEach(PressurePresetChoice.allCases) { preset in
                        let isSelected = model.pressurePreset == preset
                        Button {
                            model.applyPressurePreset(preset)
                        } label: {
                            Text(preset.label)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                        .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                        .strokeBorder(
                                            isSelected ? Color.accentColor.opacity(0.50) : Color.primary.opacity(0.08),
                                            lineWidth: 0.75
                                        )
                                )
                                .foregroundStyle(isSelected ? Color.accentColor : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            HStack {
                Button {
                    model.resetBrushDynamics()
                } label: {
                    Label("Restablecer dinámica", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 10.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .disabled(model.brushDynamics.isDefault)
                .opacity(model.brushDynamics.isDefault ? 0.45 : 1.0)
            }
        }
        .padding(14)
        .frame(width: 282)
    }
}
