import SwiftUI

/// Minimalist native macOS studio overlay designed around *ligereza*:
/// full-bleed Metal watercolor support with a translucent floating rail that
/// gently dims and yields hit-testing during every active brush stroke.
struct StudioView: View {
    @Bindable var model: StudioModel

    var body: some View {
        ZStack {
            // Full-bleed Metal watercolor surface
            CanvasRepresentable(model: model)
                .ignoresSafeArea()

            // Floating studio chrome
            if !model.isFocusMode {
                HStack(alignment: .top) {
                    studioRail
                        .padding(.leading, 14)
                        .padding(.top, 38)
                        .padding(.bottom, 16)
                        .opacity(model.isActivelyPainting ? 0.35 : 1.0)
                        .allowsHitTesting(!model.isActivelyPainting)
                        .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .transition(.move(edge: .leading).combined(with: .opacity))
            } else {
                // Quiet focus-mode exit hint
                VStack {
                    HStack {
                        Button {
                            model.toggleFocusMode()
                        } label: {
                            Label("Tab · Estudio", systemImage: "sidebar.left")
                                .font(.system(size: 10.5, weight: .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.plain)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                        )
                        .padding(.leading, 14)
                        .padding(.top, 38)
                        Spacer()
                    }
                    Spacer()
                }
                .opacity(model.isActivelyPainting ? 0.18 : 0.75)
                .allowsHitTesting(!model.isActivelyPainting)
                .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)
            }

            // Top-right camera transform badge (when zoomed, rotated, or mirrored)
            if !model.camera.isDefault {
                VStack {
                    HStack {
                        Spacer()
                        ViewportStatusPill(model: model)
                            .padding(.top, 14)
                            .padding(.trailing, 16)
                    }
                    Spacer()
                }
                .opacity(model.isActivelyPainting ? 0.30 : 1.0)
                .allowsHitTesting(!model.isActivelyPainting)
                .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)
            }

            // Bottom-right discreet telemetry HUD
            if model.showTelemetryHUD && !model.isFocusMode {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        TelemetryHUDView(model: model)
                            .padding(.trailing, 16)
                            .padding(.bottom, 14)
                    }
                }
                .opacity(model.isActivelyPainting ? 0.35 : 0.96)
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)
            }
        }
        .frame(minWidth: 960, minHeight: 640)
    }

    // MARK: - Floating Left Studio Rail

    private var studioRail: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                pigmentCaseSection
                hairlineDivider
                instrumentSection
                hairlineDivider
                slidersSection
                hairlineDivider
                studioActionsSection
                hairlineDivider
                supportControlsSection
            }
            .padding(14)
        }
        .frame(width: 214)
        .fixedSize(horizontal: true, vertical: false)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.14), radius: 20, y: 8)
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.75)
    }

    // MARK: - Section 1: Estuche de pigmentos

    private var pigmentCaseSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionHeader("Pigmentos")
                Spacer()
                Text(model.selectedPigment.code)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                ForEach(PigmentChoice.allCases) { pigment in
                    pigmentWellButton(pigment)
                }
            }
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(model.selectedPigment.name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(model.selectedPigment.traitCaption)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func pigmentWellButton(_ pigment: PigmentChoice) -> some View {
        let isSelected = model.selectedPigment == pigment
        return Button {
            model.selectedPigment = pigment
            if model.selectedTool == .waterBrush {
                model.selectedTool = .watercolorRound
            }
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    // Ceramic pan well outer rim
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                        .frame(width: 52, height: 42)

                    // Rich watercolor pigment cake
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .fill(
                            RadialGradient(
                                colors: [
                                    pigment.swatchHighlight,
                                    pigment.swatchColor,
                                    pigment.swatchDeep,
                                ],
                                center: UnitPoint(x: 0.36, y: 0.32),
                                startRadius: 3,
                                endRadius: 32
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                        )
                        .shadow(color: pigment.swatchDeep.opacity(0.35), radius: 2, y: 1)
                        .frame(width: 44, height: 34)

                    // Crisp active selection ring
                    if isSelected {
                        RoundedRectangle(cornerRadius: 11.5, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                            .frame(width: 54, height: 44)
                    }
                }

                Text(pigment.code)
                    .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
        .help("\(pigment.name) (\(pigment.code))")
    }

    // MARK: - Section 2: Útil pictórico

    private var instrumentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Útil pictórico")

            HStack(spacing: 6) {
                ForEach(ToolChoice.allCases) { tool in
                    let active = model.selectedTool == tool && !model.stylusEraserActive
                    Button {
                        model.selectedTool = tool
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tool.symbolName)
                                .font(.system(size: 11, weight: .semibold))
                            Text(tool == .watercolorRound ? "Redondo" : "Agua")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6.5)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(active ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.045))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(
                                    active ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.08),
                                    lineWidth: active ? 1.1 : 0.75
                                )
                        )
                        .foregroundStyle(active ? Color.accentColor : .primary)
                    }
                    .buttonStyle(.plain)
                    .help(tool == .watercolorRound ? "Pincel Redondo" : "Pincel de Agua (W)")
                }
            }

            if model.stylusEraserActive {
                HStack(spacing: 6) {
                    Image(systemName: "eraser.fill")
                        .font(.system(size: 10.5))
                    Text("Esponja secante (borrador)")
                        .font(.system(size: 10.5, weight: .medium))
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.orange.opacity(0.16))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.40), lineWidth: 0.75)
                )
                .foregroundStyle(.orange)
            }
        }
    }

    // MARK: - Section 3: Tactile Sliders

    private var slidersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            tactileSlider(
                title: "Tamaño",
                valueText: "\(Int(model.brushSize.rounded())) px",
                value: Binding(
                    get: { Double(model.brushSize) },
                    set: { model.brushSize = Float($0) }
                ),
                range: Double(StudioModel.minBrushSize)...Double(StudioModel.maxBrushSize)
            )

            tactileSlider(
                title: "Agua / Humedad",
                valueText: "\(Int((model.brushWater * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.brushWater) },
                    set: { model.brushWater = Float($0) }
                ),
                range: 0.0...1.0
            )

            tactileSlider(
                title: "Carga",
                valueText: "\(Int((model.brushLoad * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.brushLoad) },
                    set: { model.brushLoad = Float($0) }
                ),
                range: 0.0...1.0
            )
            .opacity(model.selectedTool == .waterBrush ? 0.45 : 1.0)
        }
    }

    private func tactileSlider(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text(valueText)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Slider(value: value, in: range)
                .controlSize(.small)
        }
    }

    // MARK: - Section 4: Studio Actions

    private var studioActionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Secado y soporte")

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 6),
                    GridItem(.flexible(), spacing: 6),
                ],
                spacing: 6
            ) {
                actionTileButton(
                    title: "Secar (D)",
                    systemImage: "wind",
                    isActive: false
                ) {
                    model.dryInstantly()
                }

                actionTileButton(
                    title: model.dryingPaused ? "Reanudar" : "Pausar",
                    systemImage: model.dryingPaused ? "play.circle.fill" : "pause.circle",
                    isActive: model.dryingPaused
                ) {
                    model.dryingPaused.toggle()
                }
                .help("Pausar o reanudar evaporación manteniendo el fluido activo")

                actionTileButton(
                    title: "Mojar todo",
                    systemImage: "humidity.fill",
                    isActive: false
                ) {
                    model.wetEntireSupport()
                }

                actionTileButton(
                    title: "Limpiar",
                    systemImage: "doc",
                    isActive: false
                ) {
                    model.clearCanvas()
                }
            }
        }
    }

    private func actionTileButton(
        title: String,
        systemImage: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .medium))
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(isActive ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(
                        isActive ? Color.accentColor.opacity(0.60) : Color.primary.opacity(0.08),
                        lineWidth: isActive ? 1.1 : 0.75
                    )
            )
            .foregroundStyle(isActive ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Section 5: Gravity, Preset, Moisture Map & Stabilization

    private var supportControlsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Collapsible Gravity / Tilt micro-control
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
                        Text("Inclinación / Gravedad")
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

            // 2K / 4K support resolution segmented switch
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Soporte")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(model.canvasPreset.detailLabel)
                        .font(.system(size: 10, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Picker("Soporte", selection: $model.canvasPreset) {
                    ForEach(CanvasPresetChoice.allCases) { preset in
                        Text("\(preset.label) (\(preset.detailLabel))").tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }

            // Moisture map toggle
            Toggle(isOn: $model.renderMoistureMap) {
                Label("Mapa de humedad", systemImage: "drop.halffull")
                    .font(.system(size: 11, weight: .medium))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            // Stabilization switch (1€ Directo / Suave)
            VStack(alignment: .leading, spacing: 4) {
                Text("Estabilización")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)

                Picker("Estabilización", selection: $model.stabilization) {
                    ForEach(StabilizationChoice.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }

            // Subtle pressure curve preset selector
            HStack {
                Text("Presión")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Presión", selection: $model.pressurePreset) {
                    ForEach(PressurePresetChoice.allCases) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.mini)
            }
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(.secondary)
    }
}
