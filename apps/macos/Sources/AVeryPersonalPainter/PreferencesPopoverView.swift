import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Liquid Glass Studio Preferences Popover:
/// - Neutral theme (*Claro piedra* / *Oscuro neutro*) via traveling glass lens selector,
/// - Left/Right handedness (*Diestro* / *Zurdo*) via traveling glass lens selector,
/// - Interactive Visual Pressure Curve Spline Editor + 3 quick presets + refractive deadzone slider,
/// - Stabilization (*Directo 1€* / *Suave*) via traveling glass lens selector,
/// - Drying speed (`0.4×..2.5×`) via refractive `AtelierSlider`,
/// - Cursor style (*Contorno del útil* vs *Punto fino*) via traveling glass lens selector,
/// - Telemetry HUD visibility toggle.
struct PreferencesPopoverView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            .frame(maxHeight: 640)
        }
        .frame(width: 294)
        .frame(maxHeight: 640)
        .liquidGlassPopoverSurface()
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 9.5) {
            Text(StudioL10n.string("PREFERENCIAS DEL ESTUDIO"))
                .font(LiquidGlassTokens.Typography.sectionHeader)
                .tracking(0.8)
                .foregroundStyle(.secondary)

            // Neutral Studio Theme
            VStack(alignment: .leading, spacing: 5) {
                Text(StudioL10n.string("Tema neutro del escritorio"))
                    .font(LiquidGlassTokens.Typography.labelMedium)
                LiquidGlassSegmentedControl(
                    options: Array(StudioThemeChoice.allCases),
                    selection: $model.studioTheme,
                    cornerRadius: 8,
                    padding: 2.5,
                    spacing: 3
                ) { theme, selected in
                    Text(theme.label)
                        .font(selected ? LiquidGlassTokens.Typography.compactSemibold : LiquidGlassTokens.Typography.compactMedium)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .padding(.vertical, 4.5)
                        .lineLimit(1)
                }
            }

            // Handedness (Studio Layout: Tool Dock & AQUA Sidebar)
            VStack(alignment: .leading, spacing: 5) {
                Text(StudioL10n.string("Disposición del estudio"))
                    .font(LiquidGlassTokens.Typography.labelMedium)
                LiquidGlassSegmentedControl(
                    options: Array(HandednessChoice.allCases),
                    selection: $model.handedness,
                    cornerRadius: 8,
                    padding: 2.5,
                    spacing: 3
                ) { hand, selected in
                    Text(hand.label)
                        .font(selected ? LiquidGlassTokens.Typography.compactSemibold : LiquidGlassTokens.Typography.compactMedium)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .padding(.vertical, 4.5)
                        .lineLimit(1)
                }
            }

            LiquidGlassDivider(.horizontal)

            // Interactive Pressure Curve Spline Editor
            VStack(alignment: .leading, spacing: 7) {
                let deadzonePercent = Int((model.pressureSpline.deadzone * 100).rounded())
                HStack {
                    Text(StudioL10n.string("Curva de presión del lápiz"))
                        .font(LiquidGlassTokens.Typography.labelSemibold)
                    Spacer()
                    Text(StudioL10n.string("Zona muerta \(deadzonePercent)%"))
                        .font(LiquidGlassTokens.Typography.monoCaption)
                        .foregroundStyle(.secondary)
                }

                // 3 Quick Presets
                HStack(spacing: 5) {
                    ForEach(PressurePresetChoice.allCases) { preset in
                        let isSelected = model.pressurePreset == preset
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
                                .font(isSelected ? LiquidGlassTokens.Typography.compactSemibold : LiquidGlassTokens.Typography.compactMedium)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4.5)
                                .liquidGlassCard(cornerRadius: 8, isSelected: isSelected, accent: accentForeground)
                                .foregroundStyle(isSelected ? accentForeground : .primary)
                        }
                        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
                        .accessibilityLabel(StudioL10n.string("Preajuste de curva de presión \(preset.label)"))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }

                PressureCurveEditorView(
                    spline: Binding(
                        get: { model.pressureSpline },
                        set: { model.updatePressureSpline($0) }
                    )
                )
                .frame(height: 104)

                // Live deadzone refractive Liquid Glass slider (0.00..0.10)
                AtelierSlider(
                    title: StudioL10n.string("Zona muerta inicial"),
                    valueText: model.pressureSpline.deadzone.formatted(.number.precision(.fractionLength(2))),
                    value: Binding(
                        get: { Double(model.pressureSpline.deadzone) },
                        set: { newValue in
                            var updated = model.pressureSpline
                            updated.deadzone = Float(newValue)
                            model.updatePressureSpline(updated)
                        }
                    ),
                    range: 0.0...0.10,
                    style: .ink
                )
            }

            LiquidGlassDivider(.horizontal)

            // Stabilization
            VStack(alignment: .leading, spacing: 5) {
                Text(StudioL10n.string("Estabilización del trazo"))
                    .font(LiquidGlassTokens.Typography.labelMedium)
                LiquidGlassSegmentedControl(
                    options: Array(StabilizationChoice.allCases),
                    selection: $model.stabilization,
                    cornerRadius: 8,
                    padding: 2.5,
                    spacing: 3
                ) { mode, selected in
                    Text(mode.label)
                        .font(selected ? LiquidGlassTokens.Typography.compactSemibold : LiquidGlassTokens.Typography.compactMedium)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .padding(.vertical, 4.5)
                        .lineLimit(1)
                }
            }

            // Drying speed (0.4x .. 2.5x) via refractive Liquid Glass slider with 1.0x haptic detent
            AtelierSlider(
                title: StudioL10n.string("Ritmo de secado"),
                valueText: "\(model.dryingSpeed.formatted(.number.precision(.fractionLength(1))))×",
                value: Binding(
                    get: { Double(model.dryingSpeed) },
                    set: { model.dryingSpeed = Float($0) }
                ),
                range: 0.4...2.5,
                style: .water,
                detentValue: 1.0
            )

            // Cursor Style
            VStack(alignment: .leading, spacing: 5) {
                Text(StudioL10n.string("Cursor sobre el soporte"))
                    .font(LiquidGlassTokens.Typography.labelMedium)
                LiquidGlassSegmentedControl(
                    options: Array(CursorStyleChoice.allCases),
                    selection: $model.cursorStyle,
                    cornerRadius: 8,
                    padding: 2.5,
                    spacing: 3
                ) { style, selected in
                    Text(style.label)
                        .font(selected ? LiquidGlassTokens.Typography.compactSemibold : LiquidGlassTokens.Typography.compactMedium)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .padding(.vertical, 4.5)
                        .lineLimit(1)
                }
            }

            LiquidGlassDivider(.horizontal)

            // Sculpted crystal AquaGlass telemetry HUD visibility toggle
            AquaGlassToggle(
                StudioL10n.string("Mostrar HUD de telemetría"),
                systemImage: "gauge.with.dots.needle.33percent",
                isOn: $model.showTelemetryHUD,
                help: StudioL10n.string("Muestra el panel técnico de telemetría sobre el borde del lienzo")
            )
        }
        .padding(13)
    }
}

/// Interactive monotone cubic Bezier pressure curve plot with 2 draggable crystal lens handles (`P1`, `P2`)
/// and shaded deadzone band.
private struct PressureCurveEditorView: View {
    @Binding var spline: PressureSplineState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @FocusState private var focusedHandle: Int?

    private let inset: CGFloat = 12

    private var curveAccent: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
    }

    var body: some View {
        GeometryReader { proxy in
            let w = max(proxy.size.width - inset * 2, 10)
            let h = max(proxy.size.height - inset * 2, 10)
            let p1 = viewPoint(normX: CGFloat(spline.p1x), normY: CGFloat(spline.p1y), w: w, h: h)
            let p2 = viewPoint(normX: CGFloat(spline.p2x), normY: CGFloat(spline.p2y), w: w, h: h)
            let startPt = viewPoint(normX: CGFloat(spline.deadzone), normY: 0, w: w, h: h)
            let endPt = viewPoint(normX: 1, normY: 1, w: w, h: h)

            ZStack {
                // Recessed Liquid Glass plot frame
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.clear)
                    .liquidGlassWell(cornerRadius: 11)

                // Deadzone shaded band
                if spline.deadzone > 0.002 {
                    let dzWidth = CGFloat(spline.deadzone) * w
                    Rectangle()
                        .fill(AtelierPalette.amberUnsaved.opacity(0.14))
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
                    ctx.stroke(grid, with: .color(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08)), lineWidth: 0.7)

                    var diag = Path()
                    diag.move(to: CGPoint(x: inset, y: inset + h))
                    diag.addLine(to: CGPoint(x: inset + w, y: inset))
                    ctx.stroke(
                        diag,
                        with: .color(Color.primary.opacity(colorScheme == .dark ? 0.20 : 0.14)),
                        style: StrokeStyle(lineWidth: 0.8, dash: [3, 3])
                    )

                    // Tangent arms
                    var arms = Path()
                    arms.move(to: startPt)
                    arms.addLine(to: p1)
                    arms.move(to: endPt)
                    arms.addLine(to: p2)
                    ctx.stroke(
                        arms,
                        with: .color(curveAccent.opacity(colorScheme == .dark ? 0.48 : 0.42)),
                        lineWidth: 1.0
                    )

                    // Evaluated monotone pressure response curve + soft area fill
                    var curve = Path()
                    var areaFill = Path()
                    areaFill.move(to: CGPoint(x: inset, y: inset + h))
                    let samples = 48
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

                    ctx.fill(
                        areaFill,
                        with: .linearGradient(
                            Gradient(colors: [
                                curveAccent.opacity(colorScheme == .dark ? 0.24 : 0.18),
                                curveAccent.opacity(0.015),
                            ]),
                            startPoint: CGPoint(x: inset, y: inset),
                            endPoint: CGPoint(x: inset, y: inset + h)
                        )
                    )
                    ctx.stroke(
                        curve,
                        with: .color(curveAccent),
                        style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round)
                    )
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                // Draggable & keyboard/VoiceOver-accessible handle P1
                accessibleControlHandle(
                    index: 1,
                    position: p1,
                    normX: spline.p1x,
                    normY: spline.p1y
                )
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let nx = Float((value.location.x - inset) / w)
                            let ny = Float(1.0 - (value.location.y - inset) / h)
                            updateHandle(index: 1, x: nx, y: ny)
                        }
                )

                // Draggable & keyboard/VoiceOver-accessible handle P2
                accessibleControlHandle(
                    index: 2,
                    position: p2,
                    normX: spline.p2x,
                    normY: spline.p2y
                )
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let nx = Float((value.location.x - inset) / w)
                            let ny = Float(1.0 - (value.location.y - inset) / h)
                            updateHandle(index: 2, x: nx, y: ny)
                        }
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(StudioL10n.string("Editor de curva de presión del lápiz"))
        }
    }

    private func updateHandle(index: Int, x: Float, y: Float) {
        var next = spline
        if index == 1 {
            next.p1x = min(max(x, 0.04), max(spline.p2x - 0.04, 0.06))
            next.p1y = min(max(y, 0.0), 1.0)
        } else {
            next.p2x = min(max(x, min(spline.p1x + 0.04, 0.94)), 0.96)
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
        normY: Float
    ) -> some View {
        let isFocused = focusedHandle == index
        let xText = normX.formatted(.number.precision(.fractionLength(2)))
        let yText = normY.formatted(.number.precision(.fractionLength(2)))

        return ZStack {
            if isFocused {
                Circle()
                    .fill(curveAccent.opacity(0.20))
                    .frame(width: 22, height: 22)
            }
            Circle()
                .fill(Color.white.opacity(colorScheme == .dark ? 0.92 : 0.98))
                .frame(width: 13, height: 13)
                .liquidGlassLens(
                    in: Circle(),
                    tint: curveAccent.opacity(isFocused ? 0.34 : 0.20),
                    interactive: false,
                    isProminent: isFocused
                )
                .overlay(
                    Circle()
                        .strokeBorder(curveAccent, lineWidth: isFocused ? 2.2 : 1.8)
                )
        }
        .frame(width: 24, height: 24)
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
    }
}
