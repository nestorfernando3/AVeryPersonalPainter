import AVeryPersonalPainterCore
import SwiftUI

/// Serene Artist-First Wetness & Reservoir Whisper Pill shown by default ONLY while a layer is wet
/// or while painting — zero FPS/ms/Hz/tiles/MiB developer clutter.
struct ArtistWetnessWhisperPill: View {
    let model: StudioModel

    var body: some View {
        let t = model.telemetry
        let isWet = t.wetStatus != .dry

        HStack(spacing: 9) {
            HStack(spacing: 5) {
                Circle()
                    .fill(wetDotColor(t.wetStatus))
                    .frame(width: 6, height: 6)
                Text(t.wetStatus.label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(isWet ? .primary : .secondary)
            }

            if !model.selectedTool.isDryMedia {
                Rectangle()
                    .fill(Color.primary.opacity(0.11))
                    .frame(width: 0.75, height: 11)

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
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.085), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
    }

    private func whisperHairline(value: Float, tint: Color) -> some View {
        let clamped = CGFloat(min(max(value, 0.0), 1.0))
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.primary.opacity(0.10))
                .frame(width: 34, height: 2.5)
            Capsule()
                .fill(tint)
                .frame(width: max(34 * clamped, clamped > 0.01 ? 2.5 : 0), height: 2.5)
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

/// Optional technical telemetry strip enabled from `Visualización → HUD de telemetría`.
struct TelemetryHUDView: View {
    let model: StudioModel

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

            divider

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

                divider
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
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.10), radius: 10, y: 3)
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.12))
            .frame(width: 0.75, height: 14)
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
                    .fill(Color.primary.opacity(0.10))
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

/// Unobtrusive camera status pill visible whenever viewport zoom/rotation/flip differs from 0° fit.
struct ViewportStatusPill: View {
    let model: StudioModel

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
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
            }
            .buttonStyle(.plain)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .help("Restablecer vista y rotación (⌘0)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
    }
}
