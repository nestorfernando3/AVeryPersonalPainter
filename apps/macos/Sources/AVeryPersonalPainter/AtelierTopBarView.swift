import AVeryPersonalPainterCore
import AppKit
import SwiftUI

@MainActor
private final class AtelierTopBarHoverState: ObservableObject {
    @Published var hoveredID: String?
}

/// Sculpted AQUA • Atelier Two-Line Crystal Liquid Glass Top Capsule centered cleanly above the
/// cotton paper safe area, paired with a coalescing Rotation droplet pill (`15° ↺`) inside
/// `LiquidGlassContainer` whenever the canvas is rotated.
/// - Line 1: Serene centered editorial header (`AVeryPersonalPainter  |  Obra sin título`).
/// - Line 2: Clean, evenly spaced 8-item typographic bar (`Archivo`, `Lienzo`, `Pigmento`, `Agua`,
///   `Capas`, `Soporte`, `Preferencias`, `Ayuda`) with zero visual badge clutter at rest.
struct AtelierTopBarView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var topBarNamespace
    @StateObject private var hoverState = AtelierTopBarHoverState()

    private var isRotated: Bool {
        abs(model.camera.rotationDegrees) >= 0.5
    }

    var body: some View {
        LiquidGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                // Main Sculpted Thick 3D Crystal Glass Lozenge
                VStack(alignment: .center, spacing: 3.5) {
                    editorialHeaderRow
                    editorialMenuRow
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 7)
                .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 20, shadowY: 7)
                .overlay(upperSpecularRibbon)
                .liquidGlassID("topBarCapsule", in: topBarNamespace)

                // Dynamic Coalescing Rotation Droplet (buds smoothly beside the top capsule ONLY when rotated != 0°)
                if isRotated {
                    rotationBadgePill
                        .liquidGlassID("topBarRotation", in: topBarNamespace, transition: .materialize)
                        .transition(.scale(scale: 0.86).combined(with: .opacity))
                }
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.14) : LiquidGlassMotion.morphSpring, value: isRotated)
        .opacity(model.isActivelyPainting ? 0.22 : 1.0)
        .allowsHitTesting(!model.isActivelyPainting)
        .animation(LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
        .onChange(of: model.isActivelyPainting) { _, isPainting in
            if isPainting {
                model.dismissTransientPopoversForStroke()
            }
        }
    }

    // MARK: - Line 1: Centered Calm Editorial Title

    private var editorialHeaderRow: some View {
        HStack(spacing: 0) {
            Text("AVeryPersonalPainter")
                .font(.system(size: 12, weight: .semibold))
                .tracking(-0.12)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.34 : 0.28))
                .frame(width: 1.0, height: 12)
                .padding(.leading, 10)
                .padding(.trailing, 4)

            documentTitleMenu
        }
    }

    private var documentTitleMenu: some View {
        let isHovered = hoverState.hoveredID == "docTitle"
        return Menu {
            documentMenuItems
        } label: {
            HStack(spacing: 5) {
                if model.hasUnsavedChanges {
                    Circle()
                        .fill(AtelierPalette.amberUnsaved)
                        .frame(width: 5.5, height: 5.5)
                        .shadow(color: AtelierPalette.amberUnsaved.opacity(0.45), radius: 2.2)
                        .help("Cambios sin guardar")
                }
                Text(model.documentDisplayTitle)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.primary.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 210, alignment: .leading)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(hoverPillBackground(isActive: false, isHovered: isHovered))
            .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.97))
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering in
            updateHover(id: "docTitle", hovering: hovering)
        }
        .help("Documento: Nuevo, Abrir, Guardar, Volver o Exportar")
    }

    @ViewBuilder
    private var documentMenuItems: some View {
        Button("Nuevo pliego… (⌘N)") {
            model.isNewDocumentSheetOpen = true
        }
        Button("Abrir .avpp… (⌘O)") {
            StudioFilePanels.openAvppDocument(model: model)
        }
        Divider()
        Button("Guardar .avpp (⌘S)") {
            StudioFilePanels.saveAvppDocument(model: model, forceSaveAs: false)
        }
        Button("Guardar como… (⇧⌘S)") {
            StudioFilePanels.saveAvppDocument(model: model, forceSaveAs: true)
        }
        Button("Volver a lo guardado") {
            StudioFilePanels.revertToSavedDocument(model: model)
        }
        .disabled(model.currentDocumentURL == nil || !model.hasUnsavedChanges)
        Divider()
        Button("Exportar imagen… (⇧⌘E)") {
            model.isExportImageSheetOpen = true
        }
    }

    // MARK: - Line 2: Clean, Evenly Spaced 8-Item Typographic Row

    private var editorialMenuRow: some View {
        HStack(spacing: 8) {
            archivoMenu
            lienzoMenu
            pigmentoButton
            aguaMenu
            capasButton
            soporteButton
            preferenciasButton
            ayudaButton
        }
    }

    private var archivoMenu: some View {
        editorialMenu(id: "menuArchivo", title: "Archivo", help: "Archivo: Nuevo, Abrir, Guardar, Volver o Exportar") {
            documentMenuItems
        }
    }

    private var lienzoMenu: some View {
        let zoomPercent = Int((Double(model.camera.zoom) * 100.0).rounded())
        let isLight = model.studioTheme == .lightStone

        return editorialMenu(
            id: "menuLienzo",
            title: "Lienzo",
            help: "Deshacer, rehacer, zoom, rotación, espejo, referencia, tema y modo foco"
        ) {
            Button("Deshacer (⌘Z)") {
                model.undo()
            }
            .disabled(!model.canUndo)

            Button("Rehacer (⇧⌘Z)") {
                model.redo()
            }
            .disabled(!model.canRedo)

            Divider()

            Button("Ajustar a ventana (⌘0)") {
                model.resetCamera()
            }
            Button("Tamaño real 100 % (⌘1)") {
                model.zoomToActualSize()
            }
            Menu("Zoom (\(zoomPercent) %)") {
                ForEach([0.25, 0.50, 1.00, 2.00] as [Float], id: \.self) { preset in
                    let pct = Int((Double(preset) * 100.0).rounded())
                    Button {
                        model.setZoomPreset(preset)
                    } label: {
                        if abs(model.camera.zoom - preset) < 0.015 {
                            Label("\(pct) %", systemImage: "checkmark")
                        } else {
                            Text("\(pct) %")
                        }
                    }
                }
            }

            Divider()

            Button("Rotar −15°") {
                model.rotateBy(degrees: -15.0)
            }
            Button("Rotar +15°") {
                model.rotateBy(degrees: 15.0)
            }
            Button("Restablecer rotación 0°") {
                model.resetRotation()
            }
            .disabled(!isRotated)

            Toggle("Reflejar horizontalmente (F)", isOn: Binding(
                get: { model.camera.flipX },
                set: { _ in model.toggleFlipX() }
            ))

            Divider()

            Button("Imagen de referencia (⇧⌘R)") {
                model.openReferencePanel()
            }
            Button(isLight ? "Cambiar a tema Oscuro neutro" : "Cambiar a tema Claro piedra") {
                withAnimation(.easeInOut(duration: 0.22)) {
                    model.studioTheme = isLight ? .darkNeutral : .lightStone
                }
            }
            Toggle("Modo Foco (Tab)", isOn: Binding(
                get: { model.isFocusMode },
                set: { _ in model.toggleFocusMode() }
            ))
            Toggle("HUD de telemetría", isOn: $model.showTelemetryHUD)
        }
    }

    private var pigmentoButton: some View {
        editorialActionButton(
            id: "itemPigmento",
            title: "Pigmento",
            isActive: model.isPaletteOpen,
            help: "Mostrar u ocultar la Paleta de Porcelana y mesa de mezcla (P)"
        ) {
            model.togglePalette()
        }
    }

    private var aguaMenu: some View {
        editorialMenu(
            id: "menuAgua",
            title: "Agua",
            help: "Enjuagar pincel, secar capa, pausar secado, humedecer soporte o mapa de humedad"
        ) {
            Button("Enjuagar útil en vaso (W)") {
                model.rinseBrush()
            }
            Button("Secar capa al instante (D)") {
                model.dryInstantly()
            }
            Button(model.dryingPaused ? "Reanudar secado" : "Pausar secado") {
                model.dryingPaused.toggle()
            }
            Divider()
            Button("Humedecer todo el soporte") {
                model.wetEntireSupport()
            }
            Toggle("Mapa de humedad", isOn: $model.renderMoistureMap)
        }
    }

    private var capasButton: some View {
        let layerCount = model.telemetryLayerCount
        let wetLabel = model.wetStatus.label

        return editorialActionButton(
            id: "itemCapas",
            title: "Capas",
            isActive: model.isLayersPopoverOpen,
            help: "Capas del soporte (\(layerCount) · \(wetLabel))"
        ) {
            model.isLayersPopoverOpen.toggle()
        }
        .accessibilityValue("\(layerCount), \(wetLabel)")
        .popover(isPresented: $model.isLayersPopoverOpen, arrowEdge: .bottom) {
            LayersPopoverView(model: model)
        }
    }

    private var soporteButton: some View {
        editorialActionButton(
            id: "itemSoporte",
            title: "Soporte",
            isActive: model.isSupportPopoverOpen,
            help: "Soporte de algodón: \(model.supportKind.label)"
        ) {
            model.isSupportPopoverOpen.toggle()
        }
        .popover(isPresented: $model.isSupportPopoverOpen, arrowEdge: .bottom) {
            SupportPopoverView(model: model)
        }
    }

    private var preferenciasButton: some View {
        editorialActionButton(
            id: "itemPreferencias",
            title: "Preferencias",
            isActive: model.isPreferencesPopoverOpen,
            help: "Preferencias del estudio (⌘,)"
        ) {
            model.isPreferencesPopoverOpen.toggle()
        }
        .popover(isPresented: $model.isPreferencesPopoverOpen, arrowEdge: .bottom) {
            PreferencesPopoverView(model: model)
        }
    }

    private var ayudaButton: some View {
        editorialActionButton(
            id: "itemAyuda",
            title: "Ayuda",
            isActive: model.isShortcutsGuideOpen,
            help: "Guía del estudio y atajos (⌘/)"
        ) {
            model.isShortcutsGuideOpen = true
        }
    }

    private func editorialActionButton(
        id: String,
        title: String,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoverState.hoveredID == id
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)

        return Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? accentFg : .primary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(hoverPillBackground(isActive: isActive, isHovered: isHovered))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
        .fixedSize()
        .onHover { hovering in
            updateHover(id: id, hovering: hovering)
        }
        .help(help)
    }

    private func editorialMenu<MenuContent: View>(
        id: String,
        title: String,
        help: String,
        @ViewBuilder content: () -> MenuContent
    ) -> some View {
        let isHovered = hoverState.hoveredID == id

        return Menu {
            content()
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(hoverPillBackground(isActive: false, isHovered: isHovered))
                .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering in
            updateHover(id: id, hovering: hovering)
        }
        .help(help)
    }

    // MARK: - Coalescing Rotation Droplet Pill

    private var rotationBadgePill: some View {
        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : LiquidGlassMotion.lensSpring) {
                model.resetRotation()
            }
        } label: {
            HStack(spacing: 4) {
                Text(String(format: "%.0f°", model.camera.rotationDegrees))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                Image(systemName: "rotate.left")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .foregroundStyle(LiquidGlassTokens.accentForeground(for: colorScheme))
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
        .liquidGlassCapsule(
            tone: .regular,
            tint: Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.14),
            interactive: true,
            shadowRadius: 14,
            shadowY: 5
        )
        .help("Restablecer rotación del pliego a 0°")
    }

    // MARK: - Optical Styling Helpers

    /// Sculpted glossy upper-edge curved glass specular highlight + cool lower crystal bounce
    /// evoking a lush blown-glass crystal lozenge catching overhead studio skylight.
    private var upperSpecularRibbon: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                // Glossy upper-edge skylight arc hugging the curved top crown
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [
                                    Color.white.opacity(0.24),
                                    Color.white.opacity(0.08),
                                    Color.clear,
                                ]
                                : [
                                    Color.white.opacity(0.86),
                                    Color.white.opacity(0.32),
                                    Color.clear,
                                ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(height: max(proxy.size.height * 0.42, 16))
                    .padding(.horizontal, 14)
                    .padding(.top, 1.5)

                // Fine bright razor highlight line right beneath the top Fresnel bevel
                Capsule(style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [
                                    Color.white.opacity(0.36),
                                    Color.clear,
                                    Color(.displayP3, red: 0.62, green: 0.88, blue: 1.0, opacity: 0.20),
                                ]
                                : [
                                    Color.white.opacity(0.98),
                                    Color.white.opacity(0.18),
                                    Color(.displayP3, red: 0.68, green: 0.90, blue: 1.0, opacity: 0.36),
                                ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1.1
                    )
                    .padding(1.2)
            }
        }
        .clipShape(Capsule(style: .continuous))
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func hoverPillBackground(isActive: Bool, isHovered: Bool) -> some View {
        if isActive {
            Capsule(style: .continuous)
                .fill(
                    LiquidGlassTokens.innerCardFill(
                        for: colorScheme,
                        isSelected: true,
                        accent: .accentColor
                    )
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            LiquidGlassTokens.bezelRim(
                                for: colorScheme,
                                accent: .accentColor,
                                isSelected: true
                            ),
                            lineWidth: 0.85
                        )
                        .allowsHitTesting(false)
                )
        } else if isHovered {
            Capsule(style: .continuous)
                .fill(
                    colorScheme == .dark
                        ? Color.white.opacity(0.10)
                        : Color.white.opacity(0.56)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            colorScheme == .dark
                                ? Color.white.opacity(0.18)
                                : Color.white.opacity(0.84),
                            lineWidth: 0.65
                        )
                        .allowsHitTesting(false)
                )
        }
    }

    private func updateHover(id: String, hovering: Bool) {
        if hovering {
            hoverState.hoveredID = id
        } else if hoverState.hoveredID == id {
            hoverState.hoveredID = nil
        }
    }
}
