import AVeryPersonalPainterCore
import SwiftUI

/// Studio Preferences Popover:
/// - Neutral theme (*Claro piedra* / *Oscuro neutro*),
/// - Left/Right handedness (*Diestro* / *Zurdo*),
/// - Interactive Visual Pressure Curve Spline Editor + 3 quick presets + deadzone slider,
/// - Stabilization (*1€ Directo* / *Suave*),
/// - Drying speed (`0.4×..2.5×`),
/// - Cursor style (*Contorno del útil* vs *Punto fino*),
/// - Telemetry HUD visibility toggle.
struct PreferencesPopoverView: View {
    @Bindable var model: StudioModel

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 13) {
                Text("PREFERENCIAS DEL ESTUDIO")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)

                // Neutral Studio Theme
                VStack(alignment: .leading, spacing: 5) {
                    Text("Tema neutro del escritorio")
                        .font(.system(size: 11, weight: .medium))
                    Picker("Tema", selection: $model.studioTheme) {
                        ForEach(StudioThemeChoice.allCases) { theme in
                            Text(theme.label).tag(theme)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                }

                // Handedness (Left / Right Studio Rail)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Disposición de la barra flotante")
                        .font(.system(size: 11, weight: .medium))
                    Picker("Mano dominante", selection: $model.handedness) {
                        ForEach(HandednessChoice.allCases) { hand in
                            Text(hand.label).tag(hand)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                }

                Divider()

                // Interactive Pressure Curve Spline Editor
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Curva de presión del lápiz")
                            .font(.system(size: 11, weight: .semibold))
                        Spacer()
                        Text("Zona muerta \(Int((model.pressureSpline.deadzone * 100).rounded()))%")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    // 3 Quick Presets
                    HStack(spacing: 5) {
                        ForEach(PressurePresetChoice.allCases) { preset in
                            let isSelected = model.pressurePreset == preset
                            Button {
                                model.applyPressurePreset(preset)
                            } label: {
                                Text(preset.label)
                                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
                                    )
                                    .foregroundStyle(isSelected ? Color.accentColor : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    PressureCurveEditorView(
                        spline: Binding(
                            get: { model.pressureSpline },
                            set: { model.updatePressureSpline($0) }
                        )
                    )
                    .frame(height: 136)

                    // Live deadzone slider (0.00..0.10)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("Zona muerta inicial")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.2f", model.pressureSpline.deadzone))
                                .font(.system(size: 10, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(model.pressureSpline.deadzone) },
                                set: { newValue in
                                    var updated = model.pressureSpline
                                    updated.deadzone = Float(newValue)
                                    model.updatePressureSpline(updated)
                                }
                            ),
                            in: 0.0...0.10
                        )
                        .controlSize(.small)
                    }
                }

                Divider()

                // Stabilization
                VStack(alignment: .leading, spacing: 5) {
                    Text("Estabilización del trazo")
                        .font(.system(size: 11, weight: .medium))
                    Picker("Estabilización", selection: $model.stabilization) {
                        ForEach(StabilizationChoice.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                }

                // Drying speed (0.4x .. 2.5x)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Ritmo de secado")
                            .font(.system(size: 11, weight: .medium))
                        Spacer()
                        Text(String(format: "%.1f×", model.dryingSpeed))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(model.dryingSpeed) },
                            set: { model.dryingSpeed = Float($0) }
                        ),
                        in: 0.4...2.5
                    )
                    .controlSize(.small)
                }

                // Cursor Style
                VStack(alignment: .leading, spacing: 5) {
                    Text("Cursor sobre el soporte")
                        .font(.system(size: 11, weight: .medium))
                    Picker("Cursor", selection: $model.cursorStyle) {
                        ForEach(CursorStyleChoice.allCases) { style in
                            Text(style.label).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                }

                Divider()

                // Telemetry HUD visibility
                Toggle(isOn: $model.showTelemetryHUD) {
                    Label("Mostrar HUD de telemetría", systemImage: "gauge.with.dots.needle.33percent")
                        .font(.system(size: 11, weight: .medium))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            .padding(14)
        }
        .frame(width: 288)
        .frame(maxHeight: 540)
    }
}

/// Interactive monotone cubic Bezier pressure curve plot with 2 draggable handles (`P1`, `P2`)
/// and shaded deadzone band.
private struct PressureCurveEditorView: View {
    @Binding var spline: PressureSplineState

    private let inset: CGFloat = 12

    var body: some View {
        GeometryReader { proxy in
            let w = max(proxy.size.width - inset * 2, 10)
            let h = max(proxy.size.height - inset * 2, 10)
            let p1 = viewPoint(normX: CGFloat(spline.p1x), normY: CGFloat(spline.p1y), w: w, h: h)
            let p2 = viewPoint(normX: CGFloat(spline.p2x), normY: CGFloat(spline.p2y), w: w, h: h)
            let startPt = viewPoint(normX: CGFloat(spline.deadzone), normY: 0, w: w, h: h)
            let endPt = viewPoint(normX: 1, normY: 1, w: w, h: h)

            ZStack {
                // Plot frame
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8)
                    )

                // Deadzone shaded band
                if spline.deadzone > 0.002 {
                    let dzWidth = CGFloat(spline.deadzone) * w
                    Rectangle()
                        .fill(Color.orange.opacity(0.14))
                        .frame(width: dzWidth, height: h)
                        .position(x: inset + dzWidth * 0.5, y: inset + h * 0.5)
                }

                // Subtle 4x4 grid + linear diagonal reference
                Canvas { ctx, _ in
                    var grid = Path()
                    for step in 1..<4 {
                        let frac = CGFloat(step) / 4.0
                        let x = inset + frac * w
                        let y = inset + frac * h
                        grid.move(to: CGPoint(x: x, y: inset))
                        grid.addLine(to: CGPoint(x: x, y: inset + h))
                        grid.move(to: CGPoint(x: inset, y: y))
                        grid.addLine(to: CGPoint(x: inset + w, y: y))
                    }
                    ctx.stroke(grid, with: .color(Color.primary.opacity(0.08)), lineWidth: 0.7)

                    var diag = Path()
                    diag.move(to: CGPoint(x: inset, y: inset + h))
                    diag.addLine(to: CGPoint(x: inset + w, y: inset))
                    ctx.stroke(
                        diag,
                        with: .color(Color.primary.opacity(0.14)),
                        style: StrokeStyle(lineWidth: 0.8, dash: [3, 3])
                    )

                    // Tangent arms
                    var arms = Path()
                    arms.move(to: startPt)
                    arms.addLine(to: p1)
                    arms.move(to: endPt)
                    arms.addLine(to: p2)
                    ctx.stroke(arms, with: .color(Color.accentColor.opacity(0.38)), lineWidth: 1.0)

                    // Evaluated monotone pressure response curve
                    var curve = Path()
                    let samples = 48
                    for i in 0...samples {
                        let raw = Float(i) / Float(samples)
                        let out = spline.evaluate(at: raw)
                        let pt = viewPoint(normX: CGFloat(raw), normY: CGFloat(out), w: w, h: h)
                        if i == 0 {
                            curve.move(to: pt)
                        } else {
                            curve.addLine(to: pt)
                        }
                    }
                    ctx.stroke(
                        curve,
                        with: .color(Color.accentColor),
                        style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round)
                    )
                }

                // Draggable handle P1
                controlHandle(position: p1)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let nx = Float((value.location.x - inset) / w)
                                let ny = Float(1.0 - (value.location.y - inset) / h)
                                var next = spline
                                next.p1x = min(max(nx, 0.04), max(spline.p2x - 0.04, 0.06))
                                next.p1y = min(max(ny, 0.0), 1.0)
                                spline = next
                            }
                    )

                // Draggable handle P2
                controlHandle(position: p2)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let nx = Float((value.location.x - inset) / w)
                                let ny = Float(1.0 - (value.location.y - inset) / h)
                                var next = spline
                                next.p2x = min(max(nx, min(spline.p1x + 0.04, 0.94)), 0.96)
                                next.p2y = min(max(ny, 0.0), 1.0)
                                spline = next
                            }
                    )
            }
        }
    }

    private func viewPoint(normX: CGFloat, normY: CGFloat, w: CGFloat, h: CGFloat) -> CGPoint {
        CGPoint(
            x: inset + min(max(normX, 0), 1) * w,
            y: inset + (1.0 - min(max(normY, 0), 1)) * h
        )
    }

    private func controlHandle(position: CGPoint) -> some View {
        Circle()
            .fill(Color.white)
            .overlay(
                Circle()
                    .strokeBorder(Color.accentColor, lineWidth: 2.0)
            )
            .shadow(color: .black.opacity(0.22), radius: 2.5, y: 1)
            .frame(width: 12, height: 12)
            .position(position)
            .contentShape(Circle().size(width: 24, height: 24))
    }
}
