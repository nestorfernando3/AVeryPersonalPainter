import AVeryPersonalPainterCore
import SwiftUI

/// Optional technical Liquid Glass telemetry strip enabled from `Visualización → HUD de telemetría`.
struct TelemetryHUDView: View {
    let model: StudioModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let t = model.telemetry
        let statusColor = wetDotColor(t.wetStatus)

        HStack(spacing: 11) {
            // Wet state indicator
            HStack(spacing: 5) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6.5, height: 6.5)
                    .shadow(
                        color: statusColor.opacity(t.wetStatus == .dry ? 0.0 : (colorScheme == .dark ? 0.52 : 0.34)),
                        radius: 3
                    )
                Text(t.wetStatus.label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.primary)
            }

            LiquidGlassDivider(.vertical(height: 14))

            // Brush reservoir micro-meters (water & pigment)
            if !model.selectedTool.isGraphite {
                HStack(spacing: 8) {
                    reservoirMeter(
                        label: "Agua",
                        value: model.selectedTool == .absorbentSponge ? 0.0 : t.brushWaterRemaining,
                        tint: colorScheme == .dark
                            ? Color(.displayP3, red: 0.44, green: 0.78, blue: 1.0, opacity: 1.0)
                            : Color(.displayP3, red: 0.22, green: 0.62, blue: 0.92, opacity: 1.0)
                    )
                    reservoirMeter(
                        label: "Pigmento",
                        value: (!model.selectedTool.usesPigmentLoad || model.stylusEraserActive || model.activeRecipe.isCleanWater)
                            ? 0.0
                            : t.brushPigmentRemaining,
                        tint: model.activeDisplayRecipeColor
                    )
                }

                LiquidGlassDivider(.vertical(height: 14))
            }

            // Numeric performance & memory stats
            HStack(spacing: 9) {
                metricCell(t.fps.formatted(.number.precision(.fractionLength(0))), unit: "FPS")
                metricCell(t.gpuFrameMs.formatted(.number.precision(.fractionLength(1))), unit: "ms")
                metricCell(t.simHz.formatted(.number.precision(.fractionLength(0))), unit: "Hz")
                metricCell("\(t.activeTiles)/\(t.totalTiles)", unit: "tiles")
                metricCell(t.vramMiB.formatted(.number.precision(.fractionLength(1))), unit: "MiB")
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 7.5)
        .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 14, shadowY: 4)
    }

    private func metricCell(_ value: String, unit: String) -> some View {
        HStack(spacing: 2.5) {
            Text(value)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.primary)
            Text(unit)
                .font(.system(size: 9.5, weight: .regular))
                .foregroundStyle(.secondary)
        }
    }

    private func reservoirMeter(label: String, value: Float, tint: Color) -> some View {
        let clamped = CGFloat(min(max(value, 0.0), 1.0))
        return VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(.secondary)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LiquidGlassTokens.recessedTrough(for: colorScheme))
                    .frame(width: 34, height: 4)
                Capsule()
                    .fill(tint)
                    .frame(width: max(34 * clamped, clamped > 0.01 ? 3 : 0), height: 4)
            }
        }
    }

    private func wetDotColor(_ status: WetStatus) -> Color {
        switch status {
        case .dry:
            Color.secondary.opacity(colorScheme == .dark ? 0.65 : 0.55)
        case .wetActive:
            colorScheme == .dark
                ? Color(.displayP3, red: 0.44, green: 0.78, blue: 1.0, opacity: 1.0)
                : Color(.displayP3, red: 0.16, green: 0.58, blue: 0.88, opacity: 1.0)
        case .wetPaused:
            colorScheme == .dark
                ? Color(.displayP3, red: 1.0, green: 0.80, blue: 0.34, opacity: 1.0)
                : Color(.displayP3, red: 0.85, green: 0.56, blue: 0.14, opacity: 1.0)
        }
    }
}

/// Unobtrusive Liquid Glass camera status pill visible whenever viewport zoom/rotation/flip differs from 0° fit.
struct ViewportStatusPill: View {
    let model: StudioModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            Text("\(Int((Double(model.camera.zoom) * 100.0).rounded()))%")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .monospacedDigit()

            if abs(model.camera.rotationDegrees) >= 0.5 {
                Text("\(model.camera.rotationDegrees.formatted(.number.precision(.fractionLength(0))))°")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if model.camera.flipX {
                Label("Espejo", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(LiquidGlassTokens.accentForeground(for: colorScheme))
            }

            Button {
                model.resetCamera()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 20, height: 20)
                    .background(
                        Circle()
                            .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.08),
                                lineWidth: 0.6
                            )
                    )
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
            .help("Restablecer vista y rotación (⌘0)")
            .accessibilityLabel("Restablecer vista")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .liquidGlassCapsule(tone: .regular, interactive: true, shadowRadius: 12, shadowY: 3)
    }
}
