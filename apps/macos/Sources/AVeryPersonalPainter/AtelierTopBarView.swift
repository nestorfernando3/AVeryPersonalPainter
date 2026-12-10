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
/// - Line 1: Editorial title (`AVeryPersonalPainter` | document menu) + discreet right-side micro-actions
///   (Undo, Redo, Zoom menu, Reference toggle, Studio Theme toggle).
/// - Line 2: Calm airy editorial quick-access row (`Archivo`, `Lienzo`, `Pigmento`, `Agua`, `Capas`,
///   `Soporte`, `Preferencias`, `Ayuda`) with direct popover anchoring.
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
                // Main Sculpted Two-Line Crystal Glass Capsule
                VStack(alignment: .center, spacing: 3) {
                    editorialHeaderRow
                    editorialMenuRow
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
                .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 18, shadowY: 6)
                .overlay(upperSpecularRibbon)
                .liquidGlassID("topBarCapsule", in: topBarNamespace)

                // Dynamic Coalescing Rotation Droplet (buds smoothly out beside the top capsule when rotated != 0°)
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

    // MARK: - Line 1: Editorial Title + Discreet Utility Micro-Actions

    private var editorialHeaderRow: some View {
        HStack(spacing: 8) {
            Text("AVeryPersonalPainter")
                .font(.system(size: 11.5, weight: .semibold))
                .tracking(-0.1)
                .foregroundStyle(.primary)
                .lineLimit(1)

            LiquidGlassDivider(.vertical(height: 11))

            documentTitleMenu

            LiquidGlassDivider(.vertical(height: 11))

            HStack(spacing: 2) {
                microIconButton(
                    id: "undo",
                    symbol: "arrow.uturn.backward",
                    disabled: !model.telemetry.canUndo,
                    isActive: false,
                    help: "Deshacer (⌘Z)"
                ) {
                    model.undo()
                }

                microIconButton(
                    id: "redo",
                    symbol: "arrow.uturn.forward",
                    disabled: !model.telemetry.canRedo,
                    isActive: false,
                    help: "Rehacer (⇧⌘Z)"
                ) {
                    model.redo()
                }

                compactZoomMenu

                microIconButton(
                    id: "reference",
                    symbol: "photo.on.rectangle.angled",
                    disabled: false,
                    isActive: model.isReferenceWindowOpen,
                    help: "Imagen de referencia (⇧⌘R)"
                ) {
                    model.openReferencePanel()
                }

                themeToggleMicroButton
            }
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
                        .frame(width: 6, height: 6)
                        .shadow(color: AtelierPalette.amberUnsaved.opacity(0.45), radius: 2.5)
                        .help("Cambios sin guardar")
                }
                Text(model.documentDisplayTitle)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(.primary.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 164, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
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

    private var compactZoomMenu: some View {
        let zoomPercent = Int((Double(model.camera.zoom) * 100.0).rounded())
        let isHovered = hoverState.hoveredID == "zoom"

        return Menu {
            Button("Ajustar a ventana (⌘0)") {
                model.resetCamera()
            }
            Button("Tamaño real 100 % (⌘1)") {
                model.zoomToActualSize()
            }
            Divider()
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
            Divider()
            Button("Restablecer rotación 0°") {
                model.resetRotation()
            }
            .disabled(!isRotated)
        } label: {
            HStack(spacing: 2.5) {
                Text("\(zoomPercent) %")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(model.camera.isDefault ? .secondary : .primary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(hoverPillBackground(isActive: false, isHovered: isHovered))
            .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering in
            updateHover(id: "zoom", hovering: hovering)
        }
        .help("Zoom y encuadre del pliego (⌘0 ajustar · ⌘1 tamaño real)")
    }

    private var themeToggleMicroButton: some View {
        let isLight = model.studioTheme == .lightStone
        return microIconButton(
            id: "theme",
            symbol: isLight ? "moon.stars.fill" : "sun.max.fill",
            disabled: false,
            isActive: false,
            help: isLight ? "Cambiar a tema Oscuro neutro" : "Cambiar a tema Claro piedra"
        ) {
            withAnimation(.easeInOut(duration: 0.22)) {
                model.studioTheme = isLight ? .darkNeutral : .lightStone
            }
        }
    }

    private func microIconButton(
        id: String,
        symbol: String,
        disabled: Bool,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoverState.hoveredID == id
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)

        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .medium))
                .frame(width: 22, height: 20)
                .background(
                    Circle()
                        .fill(
                            isActive
                                ? Color.accentColor.opacity(colorScheme == .dark ? 0.26 : 0.16)
                                : (isHovered && !disabled
                                    ? (colorScheme == .dark ? Color.white.opacity(0.11) : Color.white.opacity(0.55))
                                    : Color.clear)
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            isActive ? accentFg.opacity(0.48) : Color.clear,
                            lineWidth: 0.7
                        )
                )
                .foregroundStyle(
                    disabled
                        ? Color.secondary.opacity(0.32)
                        : (isActive ? accentFg : Color.primary.opacity(0.84))
                )
                .contentShape(Circle())
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.91))
        .disabled(disabled)
        .onHover { hovering in
            updateHover(id: id, hovering: hovering)
        }
        .help(help)
    }

    // MARK: - Line 2: Airy Editorial Quick-Access Bar

    private var editorialMenuRow: some View {
        HStack(spacing: 12) {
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
        editorialMenu(id: "menuArchivo", title: "Archivo", help: "Archivo: Nuevo, Abrir, Guardar o Exportar") {
            documentMenuItems
        }
    }

    private var lienzoMenu: some View {
        editorialMenu(id: "menuLienzo", title: "Lienzo", help: "Encuadre, espejo, humedad, referencia y modo enfoque") {
            Button("Ajustar a ventana (⌘0)") {
                model.resetCamera()
            }
            Button("Tamaño real 100 % (⌘1)") {
                model.zoomToActualSize()
            }
            Toggle("Volteo espejo (F)", isOn: Binding(
                get: { model.camera.flipX },
                set: { _ in model.toggleFlipX() }
            ))
            Divider()
            Toggle("Mapa de humedad", isOn: $model.renderMoistureMap)
            Button("Imagen de referencia (⇧⌘R)") {
                model.openReferencePanel()
            }
            Toggle("Modo enfoque (Tab)", isOn: Binding(
                get: { model.isFocusMode },
                set: { _ in model.toggleFocusMode() }
            ))
            Toggle("HUD de telemetría", isOn: $model.showTelemetryHUD)
        }
    }

    private var pigmentoButton: some View {
        let active = model.isPaletteOpen
        let isHovered = hoverState.hoveredID == "itemPigmento"
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)

        return Button {
            model.togglePalette()
        } label: {
            Text("Pigmento")
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? accentFg : .primary)
                .lineLimit(1)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(hoverPillBackground(isActive: active, isHovered: isHovered))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
        .fixedSize()
        .onHover { hovering in
            updateHover(id: "itemPigmento", hovering: hovering)
        }
        .help("Mostrar u ocultar la Paleta de Porcelana y mesa de mezcla (P)")
    }

    private var aguaMenu: some View {
        editorialMenu(id: "menuAgua", title: "Agua", help: "Enjuagar pincel, humedecer soporte o secar capa") {
            Button("Enjuagar útil en vaso (W)") {
                model.rinseBrush()
            }
            Button("Humedecer todo el soporte") {
                model.wetEntireSupport()
            }
            Button("Secar capa al instante (D)") {
                model.dryInstantly()
            }
        }
    }

    private var capasButton: some View {
        let isWetActive = model.telemetry.wetStatus == .wetActive
        let isWetPaused = model.telemetry.wetStatus == .wetPaused
        let active = model.isLayersPopoverOpen
        let isHovered = hoverState.hoveredID == "itemCapas"
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)

        return Button {
            model.isLayersPopoverOpen.toggle()
        } label: {
            HStack(spacing: 4) {
                if isWetActive || isWetPaused {
                    Circle()
                        .fill(isWetActive ? AtelierPalette.ceruleanWet : AtelierPalette.amberUnsaved)
                        .frame(width: 5, height: 5)
                        .shadow(
                            color: (isWetActive ? AtelierPalette.ceruleanWet : AtelierPalette.amberUnsaved).opacity(0.50),
                            radius: 2
                        )
                }
                Text("Capas")
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                Text("\(model.telemetry.layerCount)")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 0.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(
                                active
                                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.28 : 0.18)
                                    : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.07)
                            )
                    )
            }
            .foregroundStyle(active ? accentFg : .primary)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(hoverPillBackground(isActive: active, isHovered: isHovered))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
        .fixedSize()
        .onHover { hovering in
            updateHover(id: "itemCapas", hovering: hovering)
        }
        .help("Capas del soporte")
        .popover(isPresented: $model.isLayersPopoverOpen, arrowEdge: .bottom) {
            LayersPopoverView(model: model)
        }
    }

    private var soporteButton: some View {
        let active = model.isSupportPopoverOpen
        let isHovered = hoverState.hoveredID == "itemSoporte"
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)

        return Button {
            model.isSupportPopoverOpen.toggle()
        } label: {
            HStack(spacing: 4.5) {
                // Untouched Display P3 cotton paper macro swatch
                CottonPaperSwatchView(kind: model.supportKind, warmth: model.supportWarmth, cornerRadius: 3)
                    .frame(width: 12, height: 12)
                Text("Soporte")
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? accentFg : .primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(hoverPillBackground(isActive: active, isHovered: isHovered))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
        .fixedSize()
        .onHover { hovering in
            updateHover(id: "itemSoporte", hovering: hovering)
        }
        .help("Soporte de algodón: \(model.supportKind.label)")
        .popover(isPresented: $model.isSupportPopoverOpen, arrowEdge: .bottom) {
            SupportPopoverView(model: model)
        }
    }

    private var preferenciasButton: some View {
        let active = model.isPreferencesPopoverOpen
        let isHovered = hoverState.hoveredID == "itemPreferencias"
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)

        return Button {
            model.isPreferencesPopoverOpen.toggle()
        } label: {
            Text("Preferencias")
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? accentFg : .primary)
                .lineLimit(1)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(hoverPillBackground(isActive: active, isHovered: isHovered))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
        .fixedSize()
        .onHover { hovering in
            updateHover(id: "itemPreferencias", hovering: hovering)
        }
        .help("Preferencias del estudio (⌘,)")
        .popover(isPresented: $model.isPreferencesPopoverOpen, arrowEdge: .bottom) {
            PreferencesPopoverView(model: model)
        }
    }

    private var ayudaButton: some View {
        let active = model.isShortcutsGuideOpen
        let isHovered = hoverState.hoveredID == "itemAyuda"
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)

        return Button {
            model.isShortcutsGuideOpen = true
        } label: {
            Text("Ayuda")
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? accentFg : .primary)
                .lineLimit(1)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(hoverPillBackground(isActive: active, isHovered: isHovered))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
        .fixedSize()
        .onHover { hovering in
            updateHover(id: "itemAyuda", hovering: hovering)
        }
        .help("Guía del estudio y atajos (⌘/)")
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
                .padding(.horizontal, 6.5)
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

    /// Subtle upper curved specular highlight ribbon evoking blown crystal glass catching overhead skylight.
    private var upperSpecularRibbon: some View {
        GeometryReader { proxy in
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.white.opacity(0.18),
                                Color.white.opacity(0.05),
                                Color.clear,
                            ]
                            : [
                                Color.white.opacity(0.70),
                                Color.white.opacity(0.24),
                                Color.clear,
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(height: max(proxy.size.height * 0.36, 12))
                .padding(.horizontal, 16)
                .padding(.top, 1.5)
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
                        : Color.white.opacity(0.54)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            colorScheme == .dark
                                ? Color.white.opacity(0.18)
                                : Color.white.opacity(0.82),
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
