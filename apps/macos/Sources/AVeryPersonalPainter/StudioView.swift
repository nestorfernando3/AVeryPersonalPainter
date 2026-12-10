import AVeryPersonalPainterCore
import SwiftUI

/// Museum-calm, uncluttered native macOS Studio UI built around *ligereza* (Issue #7):
/// full-bleed Metal watercolor & graphite canvas, left/right-handed contextual rail that gently
/// dims during active strokes, collapsible "Godete Primero" Physical Palette, popovers for
/// Layers / Support / Preferences, Radial Quick Menu, and spring-loaded Option-drag HUD.
struct StudioView: View {
    @Bindable var model: StudioModel

    private var railOnRight: Bool {
        model.handedness.isRailOnRight
    }

    private var popoverEdge: Edge {
        railOnRight ? .leading : .trailing
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                // Full-bleed Metal watercolor & graphite surface
                CanvasRepresentable(model: model)
                    .ignoresSafeArea()

                // Floating Studio Rail + Collapsible Physical Palette
                if !model.isFocusMode {
                    studioChromeLayer
                        .transition(
                            .move(edge: railOnRight ? .trailing : .leading)
                                .combined(with: .opacity)
                        )
                } else {
                    focusModeExitHint
                }

                // Opposite-corner camera transform badge (when zoomed, rotated, or mirrored)
                if !model.camera.isDefault {
                    VStack {
                        HStack {
                            if !railOnRight { Spacer() }
                            ViewportStatusPill(model: model)
                                .padding(.top, 14)
                                .padding(railOnRight ? .leading : .trailing, 16)
                            if railOnRight { Spacer() }
                        }
                        Spacer()
                    }
                    .opacity(model.isActivelyPainting ? 0.30 : 1.0)
                    .allowsHitTesting(!model.isActivelyPainting)
                    .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)
                }

                // Top-center studio recovery banner & quiet toast feedback
                if model.isRecoveryBannerVisible || model.toast != nil {
                    VStack(spacing: 8) {
                        if model.isRecoveryBannerVisible {
                            recoveryBanner
                                .opacity(model.isActivelyPainting ? 0.30 : 1.0)
                                .allowsHitTesting(!model.isActivelyPainting)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        if let toast = model.toast {
                            toastPill(toast)
                                .allowsHitTesting(false)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        Spacer()
                    }
                    .padding(.top, 14)
                    .animation(.easeOut(duration: 0.18), value: model.isRecoveryBannerVisible)
                    .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)
                }

                // Spring-loaded Option+drag live Size & Water HUD pill
                if let hud = model.optionDragHUD {
                    optionDragPill(hud)
                        .position(
                            x: min(max(hud.locationYDown.x, 110), max(proxy.size.width - 110, 110)),
                            y: max(hud.locationYDown.y - 46, 44)
                        )
                        .allowsHitTesting(false)
                }

                // Opposite-corner discreet telemetry HUD
                if model.showTelemetryHUD && !model.isFocusMode {
                    VStack {
                        Spacer()
                        HStack {
                            if !railOnRight { Spacer() }
                            TelemetryHUDView(model: model)
                                .padding(railOnRight ? .leading : .trailing, 16)
                                .padding(.bottom, 14)
                            if railOnRight { Spacer() }
                        }
                    }
                    .opacity(model.isActivelyPainting ? 0.32 : 0.96)
                    .allowsHitTesting(false)
                    .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)
                }

                // Radial Quick Menu (stylus barrel / secondary button)
                if model.radialMenu.isOpen {
                    RadialMenuView(
                        model: model,
                        center: model.radialMenu.centerYDown,
                        containerSize: proxy.size
                    )
                }
            }
        }
        .frame(minWidth: 980, minHeight: 660)
        .preferredColorScheme(model.studioTheme.colorScheme)
        .sheet(isPresented: $model.isNewDocumentSheetOpen) {
            NewDocumentSheet(model: model, isPresented: $model.isNewDocumentSheetOpen)
        }
        .sheet(isPresented: $model.isExportImageSheetOpen) {
            ExportImageSheet(model: model, isPresented: $model.isExportImageSheetOpen)
        }
    }

    // MARK: - Floating Rail & Palette Assembly

    private var studioChromeLayer: some View {
        HStack(alignment: .top, spacing: 12) {
            if railOnRight {
                Spacer(minLength: 0)
                if model.isPaletteOpen {
                    PhysicalPaletteView(model: model)
                        .padding(.top, 38)
                        .padding(.bottom, 16)
                        .opacity(model.isActivelyPainting ? 0.32 : 1.0)
                        .allowsHitTesting(!model.isActivelyPainting)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                studioRail
                    .padding(.trailing, 14)
                    .padding(.top, 38)
                    .padding(.bottom, 16)
                    .opacity(model.isActivelyPainting ? 0.32 : 1.0)
                    .allowsHitTesting(!model.isActivelyPainting)
            } else {
                studioRail
                    .padding(.leading, 14)
                    .padding(.top, 38)
                    .padding(.bottom, 16)
                    .opacity(model.isActivelyPainting ? 0.32 : 1.0)
                    .allowsHitTesting(!model.isActivelyPainting)
                if model.isPaletteOpen {
                    PhysicalPaletteView(model: model)
                        .padding(.top, 38)
                        .padding(.bottom, 16)
                        .opacity(model.isActivelyPainting ? 0.32 : 1.0)
                        .allowsHitTesting(!model.isActivelyPainting)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: railOnRight ? .topTrailing : .topLeading)
        .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)
        .animation(.snappy(duration: 0.20), value: model.isPaletteOpen)
    }

    private var focusModeExitHint: some View {
        VStack {
            HStack {
                if railOnRight { Spacer() }
                Button {
                    model.toggleFocusMode()
                } label: {
                    Label("Tab · Estudio", systemImage: railOnRight ? "sidebar.right" : "sidebar.left")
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
                .padding(railOnRight ? .trailing : .leading, 14)
                .padding(.top, 38)
                if !railOnRight { Spacer() }
            }
            Spacer()
        }
        .opacity(model.isActivelyPainting ? 0.16 : 0.72)
        .allowsHitTesting(!model.isActivelyPainting)
        .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)
    }

    // MARK: - Minimalist Floating Studio Rail

    private var studioRail: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 13) {
                currentMixturePillSection
                hairlineDivider
                instrumentSection
                hairlineDivider
                contextualSlidersSection
                hairlineDivider
                globalControlsSection
            }
            .padding(13)
        }
        .frame(width: 224)
        .fixedSize(horizontal: true, vertical: false)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.14), radius: 20, y: 8)
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.75)
    }

    // MARK: - 1. Live Píldora de mezcla actual (P)

    private var currentMixturePillSection: some View {
        Button {
            model.togglePalette()
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    // Subtle water shimmer ring proportional to brushWater
                    Circle()
                        .stroke(
                            AngularGradient(
                                colors: [
                                    Color(.displayP3, red: 0.36, green: 0.74, blue: 0.96, opacity: Double(0.25 + 0.65 * model.brushWater)),
                                    Color(.displayP3, red: 0.78, green: 0.92, blue: 1.0, opacity: Double(0.20 + 0.55 * model.brushWater)),
                                    Color(.displayP3, red: 0.36, green: 0.74, blue: 0.96, opacity: Double(0.25 + 0.65 * model.brushWater)),
                                ],
                                center: .center
                            ),
                            lineWidth: 2.2
                        )
                        .frame(width: 40, height: 40)

                    // Active pigment mixture circle well
                    Circle()
                        .fill(model.activeDisplayRecipeColor)
                        .frame(width: 31, height: 31)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(0.32), lineWidth: 0.8)
                        )
                        .shadow(color: .black.opacity(0.16), radius: 2.5, y: 1)

                    if model.activeRecipe.isCleanWater {
                        Image(systemName: "drop.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(.displayP3, red: 0.14, green: 0.52, blue: 0.84, opacity: 0.95))
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(model.activeRecipeTitle)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Text("P")
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(model.isPaletteOpen ? Color.accentColor : .secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule()
                                    .fill(model.isPaletteOpen ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                            )
                    }

                    Text(model.activeRecipeSubtitle)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(model.isPaletteOpen ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        model.isPaletteOpen ? Color.accentColor.opacity(0.50) : Color.primary.opacity(0.08),
                        lineWidth: model.isPaletteOpen ? 1.0 : 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .help("Abrir o cerrar la Paleta física (P)")
    }

    // MARK: - 2. Curated 10-Instrument Switcher (Acuarela 6 + Grafito 4)

    private var instrumentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Medium family switcher
            HStack(spacing: 4) {
                mediumTabButton(.watercolor, count: 6)
                mediumTabButton(.graphite, count: 4)
            }
            .padding(2.5)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            // Curated instruments for active medium
            let tools = model.currentMedium == .watercolor
                ? ToolChoice.watercolorTools
                : ToolChoice.graphiteTools

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 5.5),
                    GridItem(.flexible(), spacing: 5.5),
                ],
                spacing: 5.5
            ) {
                ForEach(tools) { tool in
                    toolButton(tool)
                }
            }

            if model.stylusEraserActive {
                HStack(spacing: 6) {
                    Image(systemName: "eraser.fill")
                        .font(.system(size: 10))
                    Text(model.currentMedium == .graphite ? "Borrador moldeable" : "Esponja secante")
                        .font(.system(size: 10, weight: .medium))
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .foregroundStyle(.orange)
            }
        }
    }

    private func mediumTabButton(_ family: MediumFamily, count: Int) -> some View {
        let active = model.currentMedium == family
        return Button {
            guard !active else { return }
            if family == .watercolor {
                model.selectTool(model.lastWatercolorPaintTool)
            } else {
                model.selectTool(.graphite2B)
            }
        } label: {
            HStack(spacing: 4) {
                Text(family.label)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(active ? Color.accentColor.opacity(0.85) : .secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(active ? Color(nsColor: .controlBackgroundColor).opacity(0.95) : Color.clear)
            )
            .foregroundStyle(active ? .primary : .secondary)
        }
        .buttonStyle(.plain)
    }

    private func toolButton(_ tool: ToolChoice) -> some View {
        let active = model.selectedTool == tool && !model.stylusEraserActive
        return Button {
            model.selectTool(tool)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tool.symbolName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .frame(width: 13)
                Text(tool.shortName)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(active ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(
                        active ? Color.accentColor.opacity(0.60) : Color.primary.opacity(0.075),
                        lineWidth: active ? 1.05 : 0.7
                    )
            )
            .foregroundStyle(active ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
        .help(tool.name)
    }

    // MARK: - 3. Contextual Physical Sliders (Watercolor vs Graphite)

    private var contextualSlidersSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            if model.currentMedium == .watercolor {
                tactileSlider(
                    title: "Tamaño",
                    valueText: "\(Int(model.brushSize.rounded())) px",
                    value: Binding(
                        get: { Double(model.brushSize) },
                        set: { model.brushSize = Float($0) }
                    ),
                    range: Double(model.selectedTool.minSize)...Double(model.selectedTool.maxSize)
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
                .opacity(model.selectedTool.usesWater ? 1.0 : 0.40)
                .disabled(!model.selectedTool.usesWater)

                tactileSlider(
                    title: "Carga",
                    valueText: "\(Int((model.brushLoad * 100.0).rounded()))%",
                    value: Binding(
                        get: { Double(model.brushLoad) },
                        set: { model.brushLoad = Float($0) }
                    ),
                    range: 0.0...1.0
                )
                .opacity(model.selectedTool.usesPigmentLoad ? 1.0 : 0.40)
                .disabled(!model.selectedTool.usesPigmentLoad)

                // 1-tap Vaso de agua (W) & Secar (D)
                HStack(spacing: 6) {
                    compactActionButton("Vaso (W)", symbol: "drop.fill") {
                        model.rinseBrush()
                    }
                    .help("Enjuagar en el vaso de agua (W)")

                    compactActionButton("Secar (D)", symbol: "wind") {
                        model.dryInstantly()
                    }
                    .help("Secar capa al instante (D)")
                }
            } else {
                // Graphite contextual controls: Tamaño / Punta + 1-tap 2H / 2B / 6B / Borrador
                tactileSlider(
                    title: "Tamaño / Punta",
                    valueText: "\(Int(model.brushSize.rounded())) px",
                    value: Binding(
                        get: { Double(model.brushSize) },
                        set: { model.brushSize = Float($0) }
                    ),
                    range: Double(model.selectedTool.minSize)...Double(model.selectedTool.maxSize)
                )

                HStack(spacing: 4) {
                    ForEach(ToolChoice.graphiteTools) { tool in
                        let active = model.selectedTool == tool
                        Button {
                            model.selectTool(tool)
                        } label: {
                            Text(tool.shortName)
                                .font(.system(size: 10, weight: active ? .semibold : .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(active ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
                                )
                                .foregroundStyle(active ? Color.accentColor : .primary)
                        }
                        .buttonStyle(.plain)
                        .help(tool.name)
                    }
                }

                Text(
                    model.selectedTool == .kneadedEraser
                        ? "Borrador moldeable · actúa solo sobre grafito seco"
                        : "Grafito insoluble bajo veladuras · bruñido por presión"
                )
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tactileSlider(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 3.5) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text(valueText)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Slider(value: value, in: range)
                .controlSize(.small)
        }
    }

    private func compactActionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.085), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 4. Minimal Global Studio Controls

    private var globalControlsSection: some View {
        VStack(spacing: 7) {
            // Undo / Redo row
            HStack(spacing: 6) {
                Button {
                    model.undo()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Deshacer")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5.5)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7)
                    )
                    .foregroundStyle(model.telemetry.canUndo ? .primary : .tertiary)
                }
                .buttonStyle(.plain)
                .disabled(!model.telemetry.canUndo)
                .help("Deshacer (⌘Z)")

                Button {
                    model.redo()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.forward")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Rehacer")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5.5)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7)
                    )
                    .foregroundStyle(model.telemetry.canRedo ? .primary : .tertiary)
                }
                .buttonStyle(.plain)
                .disabled(!model.telemetry.canRedo)
                .help("Rehacer (⇧⌘Z)")
            }

            // Popover buttons: Capas, Soporte, Preferencias
            HStack(spacing: 5.5) {
                // Capas
                Button {
                    model.isLayersPopoverOpen.toggle()
                } label: {
                    VStack(spacing: 2.5) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "square.3.layers.3d")
                                .font(.system(size: 12, weight: .medium))
                            if model.telemetry.wetStatus != .dry {
                                Circle()
                                    .fill(Color(.displayP3, red: 0.18, green: 0.62, blue: 0.94, opacity: 1.0))
                                    .frame(width: 5.5, height: 5.5)
                                    .offset(x: 4, y: -2)
                            }
                        }
                        Text("Capas (\(model.telemetry.layerCount))")
                            .font(.system(size: 9.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(model.isLayersPopoverOpen ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                model.isLayersPopoverOpen ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                                lineWidth: 0.75
                            )
                    )
                    .foregroundStyle(model.isLayersPopoverOpen ? Color.accentColor : .primary)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $model.isLayersPopoverOpen, arrowEdge: popoverEdge) {
                    LayersPopoverView(model: model)
                }

                // Soporte
                Button {
                    model.isSupportPopoverOpen.toggle()
                } label: {
                    VStack(spacing: 2.5) {
                        Image(systemName: "doc.richtext")
                            .font(.system(size: 12, weight: .medium))
                        Text(model.supportKind.shortLabel)
                            .font(.system(size: 9.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(model.isSupportPopoverOpen ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                model.isSupportPopoverOpen ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                                lineWidth: 0.75
                            )
                    )
                    .foregroundStyle(model.isSupportPopoverOpen ? Color.accentColor : .primary)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $model.isSupportPopoverOpen, arrowEdge: popoverEdge) {
                    SupportPopoverView(model: model)
                }

                // Preferencias
                Button {
                    model.isPreferencesPopoverOpen.toggle()
                } label: {
                    VStack(spacing: 2.5) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                        Text("Ajustes")
                            .font(.system(size: 9.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(model.isPreferencesPopoverOpen ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                model.isPreferencesPopoverOpen ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                                lineWidth: 0.75
                            )
                    )
                    .foregroundStyle(model.isPreferencesPopoverOpen ? Color.accentColor : .primary)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $model.isPreferencesPopoverOpen, arrowEdge: popoverEdge) {
                    PreferencesPopoverView(model: model)
                }
            }
        }
    }

    // MARK: - Transient On-Canvas HUDs

    private func optionDragPill(_ hud: OptionDragHUDState) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Text("Tamaño")
                    .foregroundStyle(.secondary)
                Text("\(Int(hud.sizePx.rounded())) px")
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            if hud.showWater {
                Rectangle()
                    .fill(Color.primary.opacity(0.15))
                    .frame(width: 0.75, height: 11)
                HStack(spacing: 4) {
                    Text("Agua")
                        .foregroundStyle(.secondary)
                    Text("\(Int((hud.water * 100.0).rounded()))%")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
            }
        }
        .font(.system(size: 11, design: .rounded))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
    }

    private func toastPill(_ toast: StudioToast) -> some View {
        HStack(spacing: 8) {
            if let swatch = toast.swatchColor {
                Circle()
                    .fill(swatch)
                    .frame(width: 14, height: 14)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.45), lineWidth: 0.8)
                    )
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(toast.message)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                if let detail = toast.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
    }

    private var recoveryBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 1) {
                Text("Se encontró una recuperación automática")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                if let date = model.recoveryTimestamp {
                    Text("Guardado automático del \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                model.restoreAutosaveRecovery()
            } label: {
                Text("Restaurar recuperación automática")
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Color.accentColor.opacity(0.18), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)

            Button {
                model.discardAutosaveRecovery()
            } label: {
                Text("Descartar")
                    .font(.system(size: 10.5, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 0.9)
        )
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
    }
}
