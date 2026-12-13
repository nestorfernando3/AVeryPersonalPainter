import AVeryPersonalPainterCore
import SwiftUI

/// Optional technical Liquid Glass telemetry strip enabled from `Visualización → HUD de telemetría`.
struct TelemetryHUDView: View {
    let model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let t = model.telemetry
        let statusColor = wetDotColor(t.wetStatus)

        HStack(spacing: 11) {
            HStack(spacing: 5) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6.5, height: 6.5)
                    .shadow(
                        color: statusColor.opacity(t.wetStatus == .dry ? 0.0 : (colorScheme == .dark ? 0.52 : 0.34)),
                        radius: 3
                    )
                Text(t.wetStatus.label)
                    .font(LiquidGlassTokens.Typography.compactSemibold)
                    .foregroundStyle(.primary)
            }

            LiquidGlassDivider(.vertical(height: 14))

            if !model.selectedTool.isGraphite && !model.selectedTool.isMasking {
                HStack(spacing: 8) {
                    reservoirMeter(
                        label: StudioL10n.string("Agua"),
                        value: model.selectedTool == .absorbentSponge ? 0.0 : t.brushWaterRemaining,
                        tint: LiquidGlassTokens.Palette.wetActive(for: colorScheme, contrast: colorSchemeContrast)
                    )
                    reservoirMeter(
                        label: StudioL10n.string("Pigmento"),
                        value: (!model.selectedTool.usesPigmentLoad || model.stylusEraserActive || model.activeRecipe.isCleanWater)
                            ? 0.0
                            : t.brushPigmentRemaining,
                        tint: model.activeDisplayRecipeColor
                    )
                }

                LiquidGlassDivider(.vertical(height: 14))
            }

            HStack(spacing: 9) {
                metricCell(t.fps.formatted(.number.precision(.fractionLength(0))), unit: "FPS")
                metricCell(t.gpuFrameMs.formatted(.number.precision(.fractionLength(1))), unit: "ms")
                metricCell(t.simHz.formatted(.number.precision(.fractionLength(0))), unit: "Hz")
                metricCell("\(t.activeTiles)/\(t.totalTiles)", unit: StudioL10n.string("bloques"))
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
                .font(LiquidGlassTokens.Typography.monoLabel)
                .monospacedDigit()
                .foregroundStyle(.primary)
            Text(unit)
                .font(LiquidGlassTokens.Typography.micro)
                .foregroundStyle(.secondary)
        }
    }

    private func reservoirMeter(label: String, value: Float, tint: Color) -> some View {
        let clamped = CGFloat(min(max(value, 0.0), 1.0))
        return VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(LiquidGlassTokens.Typography.nano)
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
            LiquidGlassTokens.Palette.dryNeutral(for: colorScheme, contrast: colorSchemeContrast)
        case .wetActive:
            LiquidGlassTokens.Palette.wetActive(for: colorScheme, contrast: colorSchemeContrast)
        case .wetPaused:
            LiquidGlassTokens.Palette.warningAmber(for: colorScheme, contrast: colorSchemeContrast)
        }
    }
}

/// Unobtrusive Liquid Glass camera status pill visible whenever viewport zoom/rotation/flip differs from 0° fit.
struct ViewportStatusPill: View {
    let model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: "\(Int((Double(model.camera.zoom) * 100.0).rounded()))%")
                .font(LiquidGlassTokens.Typography.monoLabel)
                .monospacedDigit()

            if abs(model.camera.rotationDegrees) >= 0.5 {
                Text(verbatim: "\(model.camera.rotationDegrees.formatted(.number.precision(.fractionLength(0))))°")
                    .font(LiquidGlassTokens.Typography.monoLabel)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if model.camera.flipX {
                Label(
                    StudioL10n.string("Espejo"),
                    systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right"
                )
                .font(LiquidGlassTokens.Typography.captionMedium)
                .foregroundStyle(LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast))
            }

            Button {
                model.resetCamera()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(LiquidGlassTokens.Typography.iconMicro)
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
            .help(StudioL10n.string("Restablecer vista y rotación (⌘0)"))
            .accessibilityLabel(StudioL10n.string("Restablecer vista"))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .liquidGlassCapsule(tone: .regular, interactive: true, shadowRadius: 12, shadowY: 3)
    }
}
