import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Compact Liquid Glass Brush Dynamics Popover anchored directly on the active brush card in the
/// Studio Rail: exposes refractive `AtelierSlider`s for Opacity/Body, Flow, Extra Granulation,
/// Spacing, and Scatter, an interactive 2-handle Cubic Bézier Pressure Curve Editor with live
/// stylus pressure telemetry and crystal glass handles, quick presets, and 1-click Reset Tool.
struct BrushDynamicsPopoverView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            popoverContent
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.vertical, showsIndicators: false) {
                popoverContent
            }
            .frame(maxHeight: 420)
        }
        .frame(width: 300)
        .frame(maxHeight: 420)
        .liquidGlassPopoverSurface()
        .onExitCommand {
            model.closeBrushDynamicsPopover()
        }
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            headerSection

            LiquidGlassDivider(.horizontal)

            VStack(alignment: .leading, spacing: 3.5) {
                AtelierSlider(
                    title: StudioL10n.string("Opacidad / Cuerpo"),
                    valueText: "\(Int((model.brushDynamics.opacity * 100.0).rounded()))%",
                    value: Binding(
                        get: { Double(model.brushDynamics.opacity) },
                        set: { model.brushDynamics.opacity = Float($0) }
                    ),
                    range: 0.05...1.0,
                    style: .ink
                )

                AtelierSlider(
                    title: StudioL10n.string("Flujo"),
                    valueText: "\(Int((model.brushDynamics.flow * 100.0).rounded()))%",
                    value: Binding(
                        get: { Double(model.brushDynamics.flow) },
                        set: { model.brushDynamics.flow = Float($0) }
                    ),
                    range: 0.10...1.0,
                    style: .water
                )

                AtelierSlider(
                    title: StudioL10n.string("Granulación extra"),
                    valueText: "\(Int((model.brushDynamics.granulationBoost * 100.0).rounded()))%",
                    value: Binding(
                        get: { Double(model.brushDynamics.granulationBoost) },
                        set: { model.brushDynamics.granulationBoost = Float($0) }
                    ),
                    range: 0.0...1.0,
                    style: .pigment(model.activeDisplayRecipeColor)
                )

                HStack(spacing: 12) {
                    AtelierSlider(
                        title: StudioL10n.string("Espaciado"),
                        valueText: "\(model.brushDynamics.spacingScale.formatted(.number.precision(.fractionLength(2))))×",
                        value: Binding(
                            get: { Double(model.brushDynamics.spacingScale) },
                            set: { model.brushDynamics.spacingScale = Float($0) }
                        ),
                        range: 0.40...2.50,
                        style: .ink,
                        detentValue: 1.0
                    )

                    AtelierSlider(
                        title: StudioL10n.string("Dispersión"),
                        valueText: "\(Int((model.brushDynamics.jitter * 100.0).rounded()))%",
                        value: Binding(
                            get: { Double(model.brushDynamics.jitter) },
                            set: { model.brushDynamics.jitter = Float($0) }
                        ),
                        range: 0.0...1.0,
                        style: .ink
                    )
                }
            }

            LiquidGlassDivider(.horizontal)

            pressureCurveSection

            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.resetActiveToolToDefaults()
            } label: {
                Label(StudioL10n.string("Restablecer útil"), systemImage: "arrow.counterclockwise")
                    .font(LiquidGlassTokens.Typography.compactSemibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4.5)
                    .liquidGlassCard(cornerRadius: 9, isSelected: isToolModified, accent: accentForeground)
                    .foregroundStyle(isToolModified ? accentForeground : .secondary)
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.97))
            .disabled(!isToolModified)
            .opacity(isToolModified ? 1.0 : 0.48)
            .help(StudioL10n.string("Restablece tamaño, agua, carga y dinámica de \(model.selectedTool.name) a sus valores de taller"))
            .accessibilityLabel(StudioL10n.string("Restablecer útil \(model.selectedTool.name)"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var headerSection: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(StudioL10n.string("DINÁMICA DEL ÚTIL"))
                    .font(LiquidGlassTokens.Typography.microSemibold)
                    .tracking(0.85)
                    .foregroundStyle(.secondary)
                Text(model.selectedTool.name)
                    .font(LiquidGlassTokens.Typography.bodySemibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }

            Spacer()

            ToolGlyph(tool: model.selectedTool, size: 15, tint: accentForeground)
                .frame(width: 25, height: 25)
                .background(
                    Circle()
                        .fill(
                            LiquidGlassTokens.innerCardFill(
                                for: colorScheme,
                                isSelected: true,
                                accent: accentForeground
                            )
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            LiquidGlassTokens.bezelRim(for: colorScheme, accent: accentForeground, isSelected: true),
                            lineWidth: 0.85
                        )
                )
        }
    }

    private var pressureCurveSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(StudioL10n.string("Curva de presión"))
                    .font(LiquidGlassTokens.Typography.compactSemibold)
                    .foregroundStyle(.primary)

                Spacer()

                if activeMatchingPreset == nil {
                    Text(StudioL10n.string("Personalizada"))
                        .font(LiquidGlassTokens.Typography.tinySemibold)
                        .foregroundStyle(accentForeground)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(accentForeground.opacity(colorScheme == .dark ? 0.24 : 0.14), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(accentForeground.opacity(0.48), lineWidth: 0.65)
                        )
                }
            }

            // Preset quick-pills (Suave / Equilibrada / Firme)
            HStack(spacing: 5) {
                ForEach(PressurePresetChoice.allCases) { preset in
                    let isSelected = activeMatchingPreset == preset
                    Button {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                        if reduceMotion {
                            model.applyPressurePreset(preset)
                        } else {
                            withAnimation(LiquidGlassMotion.lensSpring) {
                                model.applyPressurePreset(preset)
                            }
                        }
                    } label: {
                        Text(preset.label)
                            .font(isSelected ? LiquidGlassTokens.Typography.captionSemibold : LiquidGlassTokens.Typography.captionMedium)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3.5)
                            .liquidGlassCard(cornerRadius: 8, isSelected: isSelected, accent: accentForeground)
                            .foregroundStyle(isSelected ? accentForeground : .primary)
                    }
                    .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
                    .accessibilityLabel(StudioL10n.string("Preajuste de curva de presión \(preset.label)"))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }

            // Interactive 2-Handle Draggable Cubic Bézier Pressure Curve Editor (100 pt)
            DynamicsPressureCurveEditorView(
                spline: Binding(
                    get: { model.pressureSpline },
                    set: { model.updatePressureSpline($0) }
                ),
                liveStylusPressure: model.liveStylusPressure
            )
            .frame(height: 100)
        }
    }
}

// MARK: - Interactive 2-Handle Cubic Bézier Pressure Curve Editor

private struct DynamicsPressureCurveEditorView: View {
    @Binding var spline: PressureSplineState
    let liveStylusPressure: Float
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var activeDragHandle: Int? = nil
    @FocusState private var focusedHandle: Int?

    private let inset: CGFloat = 12

    private var curveAccentP3: Color {
        LiquidGlassTokens.Palette.wetActive(for: colorScheme, contrast: colorSchemeContrast)
    }

    private var liveDotP3: Color {
        LiquidGlassTokens.Palette.warningAmber(for: colorScheme, contrast: colorSchemeContrast)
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
                // Recessed Liquid Glass plot basin
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.clear)
                    .liquidGlassWell(cornerRadius: 12)

                // Plot grid, linear baseline, gradient area fill, Display P3 curve, and live guides
                Canvas { ctx, _ in
                    // Deadzone subtle tint band
                    if spline.deadzone > 0.002 {
                        let dzWidth = CGFloat(spline.deadzone) * w
                        let dzRect = CGRect(x: inset, y: inset, width: dzWidth, height: h)
                        ctx.fill(Path(dzRect), with: .color(AtelierPalette.amberUnsaved.opacity(0.14)))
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
                        with: .color(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08)),
                        lineWidth: 0.65
                    )

                    // Diagonal linear reference baseline
                    var diag = Path()
                    diag.move(to: CGPoint(x: inset, y: inset + h))
                    diag.addLine(to: CGPoint(x: inset + w, y: inset))
                    ctx.stroke(
                        diag,
                        with: .color(Color.primary.opacity(colorScheme == .dark ? 0.24 : 0.18)),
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
                        with: .color(curveAccentP3.opacity(colorScheme == .dark ? 0.45 : 0.38)),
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
                .accessibilityHidden(true)

                // Subtle telemetry or axis labels overlay
                VStack {
                    HStack {
                        if hasLivePressure {
                            let rawPct = Int((clampedRaw * 100).rounded())
                            let outPct = Int((liveOut * 100).rounded())
                            Text(StudioL10n.string("Lápiz \(rawPct)% → \(outPct)%"))
                                .font(LiquidGlassTokens.Typography.monoMicro)
                                .monospacedDigit()
                                .foregroundStyle(liveDotP3)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill(liveDotP3.opacity(colorScheme == .dark ? 0.22 : 0.14))
                                )
                        } else if let handleIdx = activeDragHandle ?? focusedHandle {
                            let hx = handleIdx == 1 ? spline.p1x : spline.p2x
                            let hy = handleIdx == 1 ? spline.p1y : spline.p2y
                            Text(verbatim: "P\(handleIdx)  \(hx.formatted(.number.precision(.fractionLength(2)))) · \(hy.formatted(.number.precision(.fractionLength(2))))")
                                .font(LiquidGlassTokens.Typography.monoMicro)
                                .monospacedDigit()
                                .foregroundStyle(curveAccentP3)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill(curveAccentP3.opacity(colorScheme == .dark ? 0.22 : 0.14))
                                )
                        } else {
                            Text(StudioL10n.string("Salida"))
                                .font(LiquidGlassTokens.Typography.nano)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    Spacer()
                    HStack {
                        Spacer()
                        Text(StudioL10n.string("Presión"))
                            .font(LiquidGlassTokens.Typography.nano)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                // Draggable & keyboard/VoiceOver-accessible Handle P1 (`0.05 <= x <= p2.x - 0.06`, `0.0 <= y <= 1.0`)
                accessibleControlHandle(
                    index: 1,
                    position: p1,
                    normX: spline.p1x,
                    normY: spline.p1y,
                    isDragging: activeDragHandle == 1
                )
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($activeDragHandle) { _, state, _ in
                            state = 1
                        }
                        .onChanged { value in
                            let nx = Float((value.location.x - inset) / w)
                            let ny = Float(1.0 - (value.location.y - inset) / h)
                            updateHandle(index: 1, x: nx, y: ny)
                        }
                )

                // Draggable & keyboard/VoiceOver-accessible Handle P2 (`p1.x + 0.06 <= x <= 0.95`, `0.0 <= y <= 1.0`)
                accessibleControlHandle(
                    index: 2,
                    position: p2,
                    normX: spline.p2x,
                    normY: spline.p2y,
                    isDragging: activeDragHandle == 2
                )
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($activeDragHandle) { _, state, _ in
                            state = 2
                        }
                        .onChanged { value in
                            let nx = Float((value.location.x - inset) / w)
                            let ny = Float(1.0 - (value.location.y - inset) / h)
                            updateHandle(index: 2, x: nx, y: ny)
                        }
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(StudioL10n.string("Editor de curva de presión"))
        }
    }

    private func updateHandle(index: Int, x: Float, y: Float) {
        var next = spline
        if index == 1 {
            let maxP1X = min(max(spline.p2x - 0.06, 0.05), 0.89)
            next.p1x = min(max(x, 0.05), maxP1X)
            next.p1y = min(max(y, 0.0), 1.0)
        } else {
            let minP2X = max(min(spline.p1x + 0.06, 0.95), 0.11)
            next.p2x = min(max(x, minP2X), 0.95)
            next.p2y = min(max(y, 0.0), 1.0)
        }
        spline = next
    }

    private func nudgeHandle(index: Int, dx: Float, dy: Float) {
        let curX = index == 1 ? spline.p1x : spline.p2x
        let curY = index == 1 ? spline.p1y : spline.p2y
        updateHandle(index: index, x: curX + dx, y: curY + dy)
    }

    private func viewPoint(normX: CGFloat, normY: CGFloat, w: CGFloat, h: CGFloat) -> CGPoint {
        CGPoint(
            x: inset + min(max(normX, 0), 1) * w,
            y: inset + (1.0 - min(max(normY, 0), 1)) * h
        )
    }

    private func accessibleControlHandle(
        index: Int,
        position: CGPoint,
        normX: Float,
        normY: Float,
        isDragging: Bool
    ) -> some View {
        let isFocused = focusedHandle == index
        let isActive = isDragging || isFocused
        let size: CGFloat = isDragging && !reduceMotion ? 16.0 : 13.0
        let xText = normX.formatted(.number.precision(.fractionLength(2)))
        let yText = normY.formatted(.number.precision(.fractionLength(2)))

        return ZStack {
            if isActive {
                Circle()
                    .fill(curveAccentP3.opacity(isDragging ? 0.24 : 0.18))
                    .frame(width: 24, height: 24)
            }
            Circle()
                .fill(Color.white.opacity(colorScheme == .dark ? 0.92 : 0.98))
                .frame(width: size, height: size)
                .liquidGlassLens(
                    in: Circle(),
                    tint: curveAccentP3.opacity(isActive ? 0.35 : 0.16),
                    interactive: false,
                    isProminent: isActive
                )
                .overlay(
                    Circle()
                        .strokeBorder(curveAccentP3, lineWidth: isActive ? 2.2 : 1.8)
                )
        }
        .frame(width: 28, height: 28)
        .contentShape(Circle())
        .focusable()
        .focused($focusedHandle, equals: index)
        .onKeyPress(
            keys: [.leftArrow, .rightArrow, .upArrow, .downArrow],
            phases: [.down, .repeat]
        ) { press in
            let step: Float = press.modifiers.contains(.shift) ? 0.01 : 0.05
            switch press.key {
            case .leftArrow:
                nudgeHandle(index: index, dx: -step, dy: 0)
                return .handled
            case .rightArrow:
                nudgeHandle(index: index, dx: step, dy: 0)
                return .handled
            case .upArrow:
                nudgeHandle(index: index, dx: 0, dy: step)
                return .handled
            case .downArrow:
                nudgeHandle(index: index, dx: 0, dy: -step)
                return .handled
            default:
                return .ignored
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(StudioL10n.string("Punto de control P\(index) de curva de presión"))
        .accessibilityValue(StudioL10n.string("Entrada \(xText), salida \(yText)"))
        .accessibilityHint(StudioL10n.string("Usa las flechas para mover el punto en entrada y salida, o ajusta la salida con VoiceOver"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                nudgeHandle(index: index, dx: 0, dy: 0.05)
            case .decrement:
                nudgeHandle(index: index, dx: 0, dy: -0.05)
            @unknown default:
                break
            }
        }
        .accessibilityAction(named: Text(StudioL10n.string("Aumentar entrada"))) {
            nudgeHandle(index: index, dx: 0.05, dy: 0)
        }
        .accessibilityAction(named: Text(StudioL10n.string("Reducir entrada"))) {
            nudgeHandle(index: index, dx: -0.05, dy: 0)
        }
        .position(position)
        .animation(reduceMotion ? nil : LiquidGlassMotion.pressSpring, value: isDragging)
    }
}
