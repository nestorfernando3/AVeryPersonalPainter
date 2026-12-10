import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Compact Brush Dynamics Popover anchored directly on the active brush card in the Studio Rail:
/// exposes tactile `AtelierSlider`s for Opacity/Body, Flow, Extra Granulation, Spacing, and Scatter,
/// an interactive 2-handle Cubic Bézier Pressure Curve Editor with live stylus pressure telemetry,
/// quick presets, and a 1-click Reset Tool action (`Restablecer útil`).
struct BrushDynamicsPopoverView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme

    private var activeMatchingPreset: PressurePresetChoice? {
        for preset in PressurePresetChoice.allCases {
            let ref = PressureSplineState.fromPreset(preset, deadzone: model.pressureSpline.deadzone)
            if abs(model.pressureSpline.p1x - ref.p1x) < 0.015
                && abs(model.pressureSpline.p1y - ref.p1y) < 0.015
                && abs(model.pressureSpline.p2x - ref.p2x) < 0.015
                && abs(model.pressureSpline.p2y - ref.p2y) < 0.015 {
                return preset
            }
        }
        return nil
    }

    private var isToolModified: Bool {
        model.isToolModifiedFromDefault(model.selectedTool)
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 11) {
                headerSection

                Divider()

                VStack(alignment: .leading, spacing: 9.5) {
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

                pressureCurveSection

                Divider()

                Button {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    model.resetActiveToolToDefaults()
                } label: {
                    Label("Restablecer útil", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6.5)
                        .background(
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .fill(isToolModified ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .strokeBorder(
                                    isToolModified ? Color.accentColor.opacity(0.42) : Color.primary.opacity(0.09),
                                    lineWidth: 0.75
                                )
                        )
                        .foregroundStyle(isToolModified ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(!isToolModified)
                .opacity(isToolModified ? 1.0 : 0.48)
                .help("Restablece tamaño, agua, carga y dinámica de \(model.selectedTool.name) a sus valores de taller")
            }
            .padding(14)
        }
        .frame(width: 294)
        .frame(maxHeight: 620)
    }

    private var headerSection: some View {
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

            ToolGlyph(tool: model.selectedTool, size: 17, tint: Color.accentColor)
                .frame(width: 28, height: 28)
                .background(Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.14), in: Circle())
                .overlay(
                    Circle()
                        .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 0.75)
                )
        }
    }

    private var pressureCurveSection: some View {
        VStack(alignment: .leading, spacing: 7.5) {
            HStack(spacing: 6) {
                Text("Curva de presión")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer()

                if activeMatchingPreset == nil {
                    Text("Personalizada")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
            }

            // Preset quick-pills (Suave / Equilibrada / Firme)
            HStack(spacing: 5) {
                ForEach(PressurePresetChoice.allCases) { preset in
                    let isSelected = activeMatchingPreset == preset
                    Button {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                        withAnimation(.snappy(duration: 0.16)) {
                            model.applyPressurePreset(preset)
                        }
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

            // Interactive 2-Handle Draggable Cubic Bézier Pressure Curve Editor (~160 pt)
            DynamicsPressureCurveEditorView(
                spline: Binding(
                    get: { model.pressureSpline },
                    set: { model.updatePressureSpline($0) }
                ),
                liveStylusPressure: model.liveStylusPressure
            )
            .frame(height: 160)
        }
    }
}

// MARK: - Interactive 2-Handle Cubic Bézier Pressure Curve Editor

private struct DynamicsPressureCurveEditorView: View {
    @Binding var spline: PressureSplineState
    let liveStylusPressure: Float
    @Environment(\.colorScheme) private var colorScheme
    @GestureState private var activeDragHandle: Int? = nil

    private let inset: CGFloat = 14

    private var curveAccentP3: Color {
        colorScheme == .dark
            ? Color(.displayP3, red: 0.34, green: 0.72, blue: 0.99, opacity: 1.0)
            : Color(.displayP3, red: 0.11, green: 0.49, blue: 0.86, opacity: 1.0)
    }

    private var liveDotP3: Color {
        Color(.displayP3, red: 0.98, green: 0.62, blue: 0.18, opacity: 1.0)
    }

    var body: some View {
        GeometryReader { proxy in
            let w = max(proxy.size.width - inset * 2, 16)
            let h = max(proxy.size.height - inset * 2, 16)
            let p1 = viewPoint(normX: CGFloat(spline.p1x), normY: CGFloat(spline.p1y), w: w, h: h)
            let p2 = viewPoint(normX: CGFloat(spline.p2x), normY: CGFloat(spline.p2y), w: w, h: h)
            let startPt = viewPoint(normX: CGFloat(spline.deadzone), normY: 0, w: w, h: h)
            let endPt = viewPoint(normX: 1, normY: 1, w: w, h: h)
            let hasLivePressure = liveStylusPressure > 0.005
            let clampedRaw = min(max(liveStylusPressure, 0.0), 1.0)
            let liveOut = hasLivePressure ? spline.evaluate(at: clampedRaw) : 0.0
            let livePt = viewPoint(normX: CGFloat(clampedRaw), normY: CGFloat(liveOut), w: w, h: h)

            ZStack {
                // Recessed museum-calm plot surface
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        colorScheme == .dark
                            ? Color(.displayP3, red: 0.10, green: 0.10, blue: 0.11, opacity: 0.62)
                            : Color(.displayP3, red: 0.955, green: 0.950, blue: 0.938, opacity: 0.85)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                                lineWidth: 0.85
                            )
                    )

                // Plot grid, linear baseline, gradient area fill, Display P3 curve, and live guides
                Canvas { ctx, _ in
                    // Deadzone subtle tint band
                    if spline.deadzone > 0.002 {
                        let dzWidth = CGFloat(spline.deadzone) * w
                        let dzRect = CGRect(x: inset, y: inset, width: dzWidth, height: h)
                        ctx.fill(Path(dzRect), with: .color(AtelierPalette.amberUnsaved.opacity(0.13)))
                    }

                    // 4x4 reference gridlines
                    var grid = Path()
                    for step in 1..<4 {
                        let frac = CGFloat(step) / 4.0
                        let gx = inset + frac * w
                        let gy = inset + frac * h
                        grid.move(to: CGPoint(x: gx, y: inset))
                        grid.addLine(to: CGPoint(x: gx, y: inset + h))
                        grid.move(to: CGPoint(x: inset, y: gy))
                        grid.addLine(to: CGPoint(x: inset + w, y: gy))
                    }
                    ctx.stroke(
                        grid,
                        with: .color(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.075)),
                        lineWidth: 0.65
                    )

                    // Diagonal linear reference baseline
                    var diag = Path()
                    diag.move(to: CGPoint(x: inset, y: inset + h))
                    diag.addLine(to: CGPoint(x: inset + w, y: inset))
                    ctx.stroke(
                        diag,
                        with: .color(Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.16)),
                        style: StrokeStyle(lineWidth: 0.85, dash: [3.5, 3.0])
                    )

                    // Evaluate curve points smoothly (64 samples matching engine monotone Bézier)
                    let samples = 64
                    var curve = Path()
                    var areaFill = Path()
                    areaFill.move(to: CGPoint(x: inset, y: inset + h))
                    for i in 0...samples {
                        let raw = Float(i) / Float(samples)
                        let out = spline.evaluate(at: raw)
                        let pt = viewPoint(normX: CGFloat(raw), normY: CGFloat(out), w: w, h: h)
                        if i == 0 {
                            curve.move(to: pt)
                            areaFill.addLine(to: pt)
                        } else {
                            curve.addLine(to: pt)
                            areaFill.addLine(to: pt)
                        }
                    }
                    areaFill.addLine(to: CGPoint(x: inset + w, y: inset + h))
                    areaFill.closeSubpath()

                    // Soft Display P3 vertical gradient fill under curve
                    ctx.fill(
                        areaFill,
                        with: .linearGradient(
                            Gradient(colors: [
                                curveAccentP3.opacity(colorScheme == .dark ? 0.30 : 0.22),
                                curveAccentP3.opacity(0.015),
                            ]),
                            startPoint: CGPoint(x: inset, y: inset),
                            endPoint: CGPoint(x: inset, y: inset + h)
                        )
                    )

                    // Tangent control arms
                    var arms = Path()
                    arms.move(to: startPt)
                    arms.addLine(to: p1)
                    arms.move(to: endPt)
                    arms.addLine(to: p2)
                    ctx.stroke(
                        arms,
                        with: .color(curveAccentP3.opacity(colorScheme == .dark ? 0.45 : 0.36)),
                        style: StrokeStyle(lineWidth: 1.0, dash: [2.5, 2.0])
                    )

                    // Crisp Display P3 response curve stroke
                    ctx.stroke(
                        curve,
                        with: .color(curveAccentP3),
                        style: StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round)
                    )

                    // Live stylus pressure crosshairs + glowing curve indicator dot
                    if hasLivePressure {
                        var guide = Path()
                        guide.move(to: CGPoint(x: livePt.x, y: inset + h))
                        guide.addLine(to: livePt)
                        guide.move(to: CGPoint(x: inset, y: livePt.y))
                        guide.addLine(to: livePt)
                        ctx.stroke(
                            guide,
                            with: .color(liveDotP3.opacity(0.45)),
                            style: StrokeStyle(lineWidth: 0.9, dash: [2.5, 2.0])
                        )

                        let outerHalo = CGRect(x: livePt.x - 9, y: livePt.y - 9, width: 18, height: 18)
                        ctx.fill(Path(ellipseIn: outerHalo), with: .color(liveDotP3.opacity(0.24)))

                        let midHalo = CGRect(x: livePt.x - 5.5, y: livePt.y - 5.5, width: 11, height: 11)
                        ctx.fill(Path(ellipseIn: midHalo), with: .color(liveDotP3.opacity(0.45)))

                        let core = CGRect(x: livePt.x - 3.6, y: livePt.y - 3.6, width: 7.2, height: 7.2)
                        ctx.fill(Path(ellipseIn: core), with: .color(liveDotP3))
                        ctx.stroke(Path(ellipseIn: core), with: .color(.white.opacity(0.95)), lineWidth: 1.3)
                    }
                }
                .allowsHitTesting(false)

                // Subtle telemetry or axis labels overlay
                VStack {
                    HStack {
                        if hasLivePressure {
                            Text("Lápiz \(Int((clampedRaw * 100).rounded()))% → \(Int((liveOut * 100).rounded()))%")
                                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(liveDotP3)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill(liveDotP3.opacity(colorScheme == .dark ? 0.18 : 0.13))
                                )
                        } else if let handleIdx = activeDragHandle {
                            let hx = handleIdx == 1 ? spline.p1x : spline.p2x
                            let hy = handleIdx == 1 ? spline.p1y : spline.p2y
                            Text(String(format: "P%d  %.2f · %.2f", handleIdx, hx, hy))
                                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(curveAccentP3)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill(curveAccentP3.opacity(colorScheme == .dark ? 0.20 : 0.12))
                                )
                        } else {
                            Text("Salida")
                                .font(.system(size: 8.0, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                    }
                    Spacer()
                    HStack {
                        Spacer()
                        Text("Presión")
                            .font(.system(size: 8.0, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .allowsHitTesting(false)

                // Draggable Handle P1 (`0.05 <= x <= p2.x - 0.06`, `0.0 <= y <= 1.0`)
                controlHandle(position: p1, isDragging: activeDragHandle == 1)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($activeDragHandle) { _, state, _ in
                                state = 1
                            }
                            .onChanged { value in
                                let nx = Float((value.location.x - inset) / w)
                                let ny = Float(1.0 - (value.location.y - inset) / h)
                                var next = spline
                                let maxP1X = min(max(spline.p2x - 0.06, 0.05), 0.89)
                                next.p1x = min(max(nx, 0.05), maxP1X)
                                next.p1y = min(max(ny, 0.0), 1.0)
                                spline = next
                            }
                    )

                // Draggable Handle P2 (`p1.x + 0.06 <= x <= 0.95`, `0.0 <= y <= 1.0`)
                controlHandle(position: p2, isDragging: activeDragHandle == 2)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($activeDragHandle) { _, state, _ in
                                state = 2
                            }
                            .onChanged { value in
                                let nx = Float((value.location.x - inset) / w)
                                let ny = Float(1.0 - (value.location.y - inset) / h)
                                var next = spline
                                let minP2X = max(min(spline.p1x + 0.06, 0.95), 0.11)
                                next.p2x = min(max(nx, minP2X), 0.95)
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

    private func controlHandle(position: CGPoint, isDragging: Bool) -> some View {
        ZStack {
            if isDragging {
                Circle()
                    .fill(curveAccentP3.opacity(0.24))
                    .frame(width: 22, height: 22)
            }
            Circle()
                .fill(Color.white)
                .overlay(
                    Circle()
                        .strokeBorder(curveAccentP3, lineWidth: isDragging ? 2.4 : 2.0)
                )
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.22), radius: isDragging ? 4 : 2.5, y: 1)
                .frame(width: isDragging ? 13.5 : 12, height: isDragging ? 13.5 : 12)
        }
        .frame(width: 28, height: 28)
        .contentShape(Circle())
        .position(position)
        .animation(.snappy(duration: 0.12), value: isDragging)
    }
}
