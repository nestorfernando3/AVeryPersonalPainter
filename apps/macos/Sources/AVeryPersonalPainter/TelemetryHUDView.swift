import AVeryPersonalPainterCore
import SwiftUI

/// Serene Artist-First Liquid Glass Wetness & Reservoir Whisper Pill shown by default ONLY while
/// a layer is wet or while painting — zero FPS/ms/Hz/tiles/MiB developer clutter.
struct ArtistWetnessWhisperPill: View {
    let model: StudioModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let t = model.telemetry
        let isWet = t.wetStatus != .dry

        HStack(spacing: 9) {
            HStack(spacing: 5) {
                Circle()
                    .fill(wetDotColor(t.wetStatus))
                    .frame(width: 6, height: 6)
                    .shadow(color: wetDotColor(t.wetStatus).opacity(isWet ? 0.50 : 0.0), radius: 3)
                Text(t.wetStatus.label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(isWet ? .primary : .secondary)
            }

            if !model.selectedTool.isDryMedia {
                LiquidGlassDivider(.vertical(height: 11))

                VStack(alignment: .leading, spacing: 3) {
                    whisperHairline(
                        value: model.selectedTool == .absorbentSponge ? 0.0 : t.brushWaterRemaining,
                        tint: AtelierPalette.ceruleanWet
                    )
                    whisperHairline(
                        value: (!model.selectedTool.usesPigmentLoad || model.stylusEraserActive || model.activeRecipe.isCleanWater)
                            ? 0.0
                            : t.brushPigmentRemaining,
                        tint: model.activeDisplayRecipeColor
                    )
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6.5)
        .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 12, shadowY: 3)
    }

    private func whisperHairline(value: Float, tint: Color) -> some View {
        let clamped = CGFloat(min(max(value, 0.0), 1.0))
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(LiquidGlassTokens.recessedTrough(for: colorScheme))
                .frame(width: 34, height: 2.8)
            Capsule()
                .fill(tint)
                .frame(width: max(34 * clamped, clamped > 0.01 ? 2.8 : 0), height: 2.8)
        }
    }

    private func wetDotColor(_ status: WetStatus) -> Color {
        switch status {
        case .dry:
            Color.secondary.opacity(0.48)
        case .wetActive:
            AtelierPalette.ceruleanWet
        case .wetPaused:
            AtelierPalette.amberUnsaved
        }
    }
}

/// Optional technical Liquid Glass telemetry strip enabled from `Visualización → HUD de telemetría`.
struct TelemetryHUDView: View {
    let model: StudioModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let t = model.telemetry

        HStack(spacing: 11) {
            // Wet state indicator
            HStack(spacing: 5) {
                Circle()
                    .fill(wetDotColor(t.wetStatus))
                    .frame(width: 6.5, height: 6.5)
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
                        tint: Color(.displayP3, red: 0.24, green: 0.64, blue: 0.92, opacity: 1.0)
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
                metricCell(String(format: "%.0f", t.fps), unit: "FPS")
                metricCell(String(format: "%.1f", t.gpuFrameMs), unit: "ms")
                metricCell(String(format: "%.0f", t.simHz), unit: "Hz")
                metricCell("\(t.activeTiles)/\(t.totalTiles)", unit: "tiles")
                metricCell(String(format: "%.1f", t.vramMiB), unit: "MiB")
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
            Color.secondary.opacity(0.55)
        case .wetActive:
            Color(.displayP3, red: 0.22, green: 0.65, blue: 0.94, opacity: 1.0)
        case .wetPaused:
            Color(.displayP3, red: 0.88, green: 0.62, blue: 0.18, opacity: 1.0)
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
                Text(String(format: "%.0f°", model.camera.rotationDegrees))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if model.camera.flipX {
                Label("Espejo", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }

            Button {
                model.resetCamera()
            } label: {
                Text("0°")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule()
                            .fill(colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.06))
                    )
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
            .help("Restablecer vista y rotación (⌘0)")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .liquidGlassCapsule(tone: .regular, interactive: true, shadowRadius: 12, shadowY: 3)
    }
}
