import AVeryPersonalPainterCore
import SwiftUI

/// Support & Physics Popover exposing all 4 curated cotton papers, live paper warmth,
/// pre-wetting, collapsible gravity/tilt level, drying pause, moisture map, and sheet formats.
struct SupportPopoverView: View {
    @Bindable var model: StudioModel

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 13) {
                Text("SOPORTE Y FÍSICA")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)

                // 4 Curated Cotton Papers
                VStack(alignment: .leading, spacing: 6) {
                    Text("Papel de algodón")
                        .font(.system(size: 11, weight: .semibold))

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 7),
                            GridItem(.flexible(), spacing: 7),
                        ],
                        spacing: 7
                    ) {
                        ForEach(SupportKindChoice.allCases) { kind in
                            paperCard(kind)
                        }
                    }
                }

                // Live paper warmth slider
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Calidez del papel")
                            .font(.system(size: 11, weight: .medium))
                        Spacer()
                        Text("\(Int((model.supportWarmth * 100.0).rounded()))%")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(model.supportWarmth) },
                            set: { model.setSupportWarmth(Float($0)) }
                        ),
                        in: 0.0...1.0
                    )
                    .controlSize(.small)
                }

                // Pre-wet whole sheet
                Button {
                    model.wetEntireSupport()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "humidity.fill")
                            .font(.system(size: 11))
                        Text("Humedecer todo el soporte")
                            .font(.system(size: 11, weight: .medium))
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)

                Divider()

                // Collapsible circular spirit-level Gravity/Tilt micro-control
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            model.isGravityExpanded.toggle()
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
                                .foregroundStyle(model.gravityAngleDegrees > 1.0 ? Color.accentColor : .secondary)
                            Image(systemName: model.isGravityExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if model.isGravityExpanded {
                        GravityLevelView(model: model)
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    }
                }

                Divider()

                // Physics toggles
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: $model.dryingPaused) {
                        Label("Pausar secado", systemImage: "pause.circle")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)

                    Toggle(isOn: $model.renderMoistureMap) {
                        Label("Mapa de humedad", systemImage: "drop.halffull")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }

                Divider()

                // Sheet format selector
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Formato del pliego")
                            .font(.system(size: 11, weight: .semibold))
                        Spacer()
                        Text(model.canvasPreset.detailLabel)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    Picker("Formato del pliego", selection: $model.canvasPreset) {
                        ForEach(CanvasPresetChoice.allCases) { preset in
                            Text("\(preset.label) (\(preset.detailLabel))").tag(preset)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .controlSize(.small)
                }
            }
            .padding(14)
        }
        .frame(width: 286)
        .frame(maxHeight: 500)
    }

    private func paperCard(_ kind: SupportKindChoice) -> some View {
        let selected = model.supportKind == kind
        return Button {
            model.setSupport(kind: kind)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(kind.swatchTint)
                    .frame(height: 24)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.6)
                    )

                Text(kind.label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(kind.caption)
                    .font(.system(size: 8.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        selected ? Color.accentColor : Color.primary.opacity(0.08),
                        lineWidth: selected ? 1.3 : 0.7
                    )
            )
        }
        .buttonStyle(.plain)
    }
}
