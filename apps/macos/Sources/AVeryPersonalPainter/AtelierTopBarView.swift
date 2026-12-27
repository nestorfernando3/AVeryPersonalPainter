import AVeryPersonalPainterCore
import AppKit
import SwiftUI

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

    var body: some View {
        LiquidGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                // Main Sculpted Thick 3D Crystal Glass Lozenge
                VStack(alignment: .center, spacing: 3.5) {
                    editorialHeaderRow
                    editorialMenuRow
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 7)
                .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 20, shadowY: 7)
                .overlay(upperSpecularRibbon)
                .liquidGlassID("topBarCapsule", in: topBarNamespace)

                // Isolated leaf: 120 Hz camera rotation never invalidates the main top bar capsule.
                AtelierTopBarRotationDroplet(model: model, namespace: topBarNamespace)
            }
        }
        .opacity(model.isChromeDimmedForStroke ? 0.22 : 1.0)
        .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isChromeDimmedForStroke)
        .onChange(of: model.isChromeDimmedForStroke) { _, isDimmed in
            if isDimmed {
                model.dismissTransientPopoversForStroke()
            }
        }
    }

    // MARK: - Line 1: Centered Calm Editorial Title

    private var editorialHeaderRow: some View {
        HStack(spacing: 0) {
            Text(verbatim: "AVeryPersonalPainter")
                .font(LiquidGlassTokens.Typography.controlTitle)
                .tracking(-0.12)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.34 : 0.28))
                .frame(width: 1.0, height: 12)
                .padding(.leading, 10)
                .padding(.trailing, 4)

            AtelierDocumentTitleMenu(model: model)
        }
    }

    // MARK: - Line 2: Clean, Evenly Spaced 8-Item Typographic Row

    private var editorialMenuRow: some View {
        HStack(spacing: 4) {
            AtelierEditorialMenuItem(
                title: StudioL10n.string("Archivo"),
                help: StudioL10n.string("Archivo: Nuevo, Abrir, Guardar, Volver o Exportar")
            ) {
                AtelierDocumentMenuItems(model: model)
            }

            // Isolated leaf so 120 Hz camera zoom/rotation updates never invalidate sibling items.
            AtelierLienzoMenuItem(model: model)

            AtelierEditorialActionItem(
                title: StudioL10n.string("Pigmento"),
                isActive: model.isPaletteUnfolded,
                help: StudioL10n.string("Desplegar o plegar la paleta y su mesa de mezcla (P)")
            ) {
                model.togglePalette()
            }

            AtelierEditorialMenuItem(
                title: StudioL10n.string("Agua"),
                help: StudioL10n.string("Enjuagar pincel, secar capa, pausar secado, humedecer soporte o mapa de humedad")
            ) {
                Button(StudioL10n.string("Enjuagar útil en vaso (W)")) {
                    model.rinseBrush()
                }
                Button(StudioL10n.string("Secar capa al instante (D)")) {
                    model.dryInstantly()
                }
                Button(model.dryingPaused ? StudioL10n.string("Reanudar secado") : StudioL10n.string("Pausar secado")) {
                    model.dryingPaused.toggle()
                }
                Divider()
                Button(StudioL10n.string("Humedecer todo el soporte")) {
                    model.wetEntireSupport()
                }
                Toggle(StudioL10n.string("Mapa de humedad"), isOn: $model.renderMoistureMap)
            }

            // Isolated leaf so wetStatus / telemetryLayerCount changes never invalidate the top bar.
            AtelierCapasButton(model: model)
            soporteButton
            preferenciasButton
            ayudaButton
        }
    }

    private var soporteButton: some View {
        AtelierEditorialActionItem(
            title: StudioL10n.string("Soporte"),
            isActive: model.isSupportPopoverOpen,
            help: StudioL10n.string("Soporte de algodón: \(model.supportKind.label)")
        ) {
            model.isSupportPopoverOpen.toggle()
        }
        .popover(isPresented: $model.isSupportPopoverOpen, arrowEdge: .bottom) {
            SupportPopoverView(model: model)
        }
    }

    private var preferenciasButton: some View {
        AtelierEditorialActionItem(
            title: StudioL10n.string("Preferencias"),
            isActive: model.isPreferencesPopoverOpen,
            help: StudioL10n.string("Preferencias del estudio (⌘,)")
        ) {
            model.isPreferencesPopoverOpen.toggle()
        }
        .popover(isPresented: $model.isPreferencesPopoverOpen, arrowEdge: .bottom) {
            PreferencesPopoverView(model: model)
        }
    }

    private var ayudaButton: some View {
        AtelierEditorialActionItem(
            title: StudioL10n.string("Ayuda"),
            isActive: model.isShortcutsGuideOpen,
            help: StudioL10n.string("Guía del estudio y atajos (⌘/)")
        ) {
            model.isShortcutsGuideOpen = true
        }
    }

    // MARK: - Optical Styling Helpers

    /// Sculpted glossy upper-edge curved glass specular highlight + cool lower crystal bounce
    /// evoking a lush blown-glass crystal lozenge catching overhead studio skylight.
    private var upperSpecularRibbon: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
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

                Capsule(style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [
                                    Color.white.opacity(0.36),
                                    Color.clear,
                                    LiquidGlassTokens.Ramp.cerulean810a.opacity(0.20),
                                ]
                                : [
                                    Color.white.opacity(0.98),
                                    Color.white.opacity(0.18),
                                    LiquidGlassTokens.Ramp.cerulean840.opacity(0.36),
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
}

// MARK: - Isolated Per-Item Hover & Camera Leaves

fileprivate struct AtelierDocumentMenuItems: View {
    let model: StudioModel

    var body: some View {
        Button(StudioL10n.string("Nuevo pliego… (⌘N)")) {
            model.isNewDocumentSheetOpen = true
        }
        Button(StudioL10n.string("Abrir .avpp… (⌘O)")) {
            StudioFilePanels.openAvppDocument(model: model)
        }
        Divider()
        Button(StudioL10n.string("Guardar .avpp (⌘S)")) {
            StudioFilePanels.saveAvppDocument(model: model, forceSaveAs: false)
        }
        Button(StudioL10n.string("Guardar como… (⇧⌘S)")) {
            StudioFilePanels.saveAvppDocument(model: model, forceSaveAs: true)
        }
        Button(StudioL10n.string("Volver a lo guardado")) {
            StudioFilePanels.revertToSavedDocument(model: model)
        }
        .disabled(model.currentDocumentURL == nil || !model.hasUnsavedChanges)
        Divider()
        Button(StudioL10n.string("Exportar imagen… (⇧⌘E)")) {
            model.isExportImageSheetOpen = true
        }
        Button(StudioL10n.string("Importar imagen… (⇧⌘I)")) {
            StudioFilePanels.importImage(model: model)
        }
        Button(StudioL10n.string("Imprimir… (⌘P)")) {
            ArtworkPrinting.print(model: model)
        }
    }
}

fileprivate struct AtelierDocumentTitleMenu: View {
    let model: StudioModel
    fileprivate var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Menu {
            AtelierDocumentMenuItems(model: model)
        } label: {
            HStack(spacing: 5) {
                if model.hasUnsavedChanges {
                    Circle()
                        .fill(AtelierPalette.amberUnsaved)
                        .frame(width: 5.5, height: 5.5)
                        .shadow(color: AtelierPalette.amberUnsaved.opacity(0.45), radius: 2.2)
                        .help(StudioL10n.string("Cambios sin guardar"))
                }
                Text(model.documentDisplayTitle)
                    .font(LiquidGlassTokens.Typography.label)
                    .foregroundStyle(.primary.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 210, alignment: .leading)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background {
                if isHovered {
                    Capsule(style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.56))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.84),
                                    lineWidth: 0.65
                                )
                                .allowsHitTesting(false)
                        )
                        .transition(.opacity)
                }
            }
            .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.97))
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering in
            guard isHovered != hovering else { return }
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(LiquidGlassMotion.hoverEase) {
                    isHovered = hovering
                }
            }
        }
        .help(StudioL10n.string("Documento: Nuevo, Abrir, Guardar, Volver o Exportar"))
    }
}

fileprivate struct AtelierCapasButton: View {
    @Bindable var model: StudioModel

    var body: some View {
        let layerCount = Int(model.telemetryLayerCount)
        let wetLabel = model.wetStatus.label

        AtelierEditorialActionItem(
            title: StudioL10n.string("Capas"),
            isActive: model.isLayersPopoverOpen,
            help: StudioL10n.string("Capas del soporte (\(layerCount) · \(wetLabel))")
        ) {
            model.isLayersPopoverOpen.toggle()
        }
        .accessibilityValue("\(layerCount), \(wetLabel)")
        .popover(isPresented: $model.isLayersPopoverOpen, arrowEdge: .bottom) {
            LayersPopoverView(model: model)
        }
    }
}

fileprivate struct AtelierLienzoMenuItem: View {
    @Bindable var model: StudioModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let zoomPercent = Int((Double(model.camera.zoom) * 100.0).rounded())
        let isRotated = abs(model.camera.rotationDegrees) >= 0.5
        let isLight = model.studioTheme == .lightStone
        let rotLeftKeys = ShortcutsCatalog.entry(for: .rotateLeft15).displayKeys
        let rotRightKeys = ShortcutsCatalog.entry(for: .rotateRight15).displayKeys
        let resetRotKeys = ShortcutsCatalog.entry(for: .resetRotation).displayKeys
        let flipKeys = ShortcutsCatalog.entry(for: .toggleFlipX).displayKeys
        let refKeys = ShortcutsCatalog.entry(for: .referenceImagePanel).displayKeys
        let focusKeys = ShortcutsCatalog.entry(for: .toggleFocusMode).displayKeys

        AtelierEditorialMenuItem(
            title: StudioL10n.string("Lienzo"),
            help: StudioL10n.string("Deshacer, rehacer, zoom, rotación, espejo, referencia, tema y modo foco")
        ) {
            Button(StudioL10n.string("Deshacer (⌘Z)")) {
                model.undo()
            }
            .disabled(!model.canUndo)

            Button(StudioL10n.string("Rehacer (⇧⌘Z)")) {
                model.redo()
            }
            .disabled(!model.canRedo)

            Divider()

            Button(StudioL10n.string("Selección rectangular (⇧⌘M)")) {
                model.beginSelection(.rectangle)
            }
            Button(StudioL10n.string("Selección con lazo")) {
                model.beginSelection(.lasso)
            }

            Divider()

            Button(StudioL10n.string("Ajustar a ventana (⌘0)")) {
                model.resetCamera()
            }
            Button(StudioL10n.string("Tamaño real 100 % (⌘1)")) {
                model.zoomToActualSize()
            }
            Menu(StudioL10n.string("Zoom (\(zoomPercent) %)")) {
                ForEach([0.25, 0.50, 1.00, 2.00] as [Float], id: \.self) { preset in
                    let pct = Int((Double(preset) * 100.0).rounded())
                    Button {
                        model.setZoomPreset(preset)
                    } label: {
                        if abs(model.camera.zoom - preset) < 0.015 {
                            Label("\(pct) %", systemImage: "checkmark")
                        } else {
                            Text(verbatim: "\(pct) %")
                        }
                    }
                }
            }

            Divider()

            Button(StudioL10n.string("Rotar −15° (\(rotLeftKeys))")) {
                model.rotateBy(degrees: -15.0)
            }
            Button(StudioL10n.string("Rotar +15° (\(rotRightKeys))")) {
                model.rotateBy(degrees: 15.0)
            }
            Button(StudioL10n.string("Restablecer rotación 0° (\(resetRotKeys))")) {
                model.resetRotation()
            }
            .disabled(!isRotated)

            Toggle(StudioL10n.string("Reflejar horizontalmente (\(flipKeys))"), isOn: Binding(
                get: { model.camera.flipX },
                set: { _ in model.toggleFlipX() }
            ))

            Divider()

            Button(StudioL10n.string("Imagen de referencia (\(refKeys))")) {
                model.openReferencePanel()
            }
            Button(isLight ? StudioL10n.string("Cambiar a tema Oscuro neutro") : StudioL10n.string("Cambiar a tema Claro piedra")) {
                if reduceMotion {
                    model.studioTheme = isLight ? .darkNeutral : .lightStone
                } else {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        model.studioTheme = isLight ? .darkNeutral : .lightStone
                    }
                }
            }
            Toggle(StudioL10n.string("Modo enfoque (\(focusKeys))"), isOn: Binding(
                get: { model.isFocusMode },
                set: { _ in model.toggleFocusMode() }
            ))
            Toggle(StudioL10n.string("HUD de telemetría"), isOn: $model.showTelemetryHUD)
        }
    }
}

fileprivate struct AtelierTopBarRotationDroplet: View {
    let model: StudioModel
    let namespace: Namespace.ID
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isRotated = abs(model.camera.rotationDegrees) >= 0.5
        Group {
            if isRotated {
                let formattedDeg = "\(model.camera.rotationDegrees.formatted(.number.precision(.fractionLength(0))))°"
                let resetRotKeys = ShortcutsCatalog.entry(for: .resetRotation).displayKeys
                Button {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    if reduceMotion {
                        model.resetRotation()
                    } else {
                        withAnimation(LiquidGlassMotion.lensSpring) {
                            model.resetRotation()
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(formattedDeg)
                            .font(LiquidGlassTokens.Typography.monoLabel)
                            .monospacedDigit()
                        Image(systemName: "arrow.counterclockwise")
                            .font(LiquidGlassTokens.Typography.iconMicro)
                    }
                    .foregroundStyle(LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
                .liquidGlassCapsule(
                    tone: .regular,
                    tint: LiquidGlassTokens.aquaCeruleanLight.opacity(colorScheme == .dark ? 0.22 : 0.18),
                    interactive: true,
                    shadowRadius: 14,
                    shadowY: 5
                )
                .help(StudioL10n.string("Restablecer rotación del pliego a 0° (\(resetRotKeys))"))
                .accessibilityLabel(StudioL10n.string("Rotación del pliego \(formattedDeg), pulsar para restablecer a 0°"))
                .liquidGlassID("topBarRotation", in: namespace, transition: .materialize)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.86).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : LiquidGlassMotion.morphSpring, value: isRotated)
    }
}

fileprivate struct AtelierEditorialActionItem: View {
    let title: String
    let isActive: Bool
    let help: String
    let action: () -> Void

    fileprivate var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        Button(action: action) {
            Text(title)
                .font(isActive ? LiquidGlassTokens.Typography.labelSemibold : LiquidGlassTokens.Typography.labelMedium)
                .foregroundStyle(isActive ? accentFg : .primary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(AtelierEditorialItemBackground(isActive: isActive, isHovered: isHovered))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
        .fixedSize()
        .onHover { hovering in
            guard isHovered != hovering else { return }
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(LiquidGlassMotion.hoverEase) {
                    isHovered = hovering
                }
            }
        }
        .help(help)
    }
}

fileprivate struct AtelierEditorialMenuItem<MenuContent: View>: View {
    let title: String
    let help: String
    @ViewBuilder let content: () -> MenuContent

    fileprivate var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Menu {
            content()
        } label: {
            Text(title)
                .font(LiquidGlassTokens.Typography.labelMedium)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(AtelierEditorialItemBackground(isActive: false, isHovered: isHovered))
                .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering in
            guard isHovered != hovering else { return }
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(LiquidGlassMotion.hoverEase) {
                    isHovered = hovering
                }
            }
        }
        .help(help)
    }
}

fileprivate struct AtelierEditorialItemBackground: View {
    let isActive: Bool
    let isHovered: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let dark = colorScheme == .dark
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)

        ZStack {
            if isActive {
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: dark
                                ? [
                                    LiquidGlassTokens.aquaCeruleanLight.opacity(0.24),
                                    accentFg.opacity(0.14),
                                ]
                                : [
                                    LiquidGlassTokens.aquaCeruleanLight.opacity(0.46),
                                    accentFg.opacity(0.12),
                                ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: dark
                                        ? [
                                            Color.white.opacity(0.46),
                                            LiquidGlassTokens.aquaCeruleanLight.opacity(0.50),
                                            accentFg.opacity(0.28),
                                        ]
                                        : [
                                            Color.white.opacity(0.96),
                                            LiquidGlassTokens.aquaCeruleanLight.opacity(0.76),
                                            accentFg.opacity(0.32),
                                        ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.85
                            )
                            .allowsHitTesting(false)
                    )
                    .shadow(
                        color: accentFg.opacity(dark ? 0.24 : 0.14),
                        radius: 4.0,
                        y: 1.0
                    )
            }

            if isHovered {
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: dark
                                ? [
                                    Color.white.opacity(isActive ? 0.10 : 0.15),
                                    LiquidGlassTokens.aquaCeruleanLight.opacity(isActive ? 0.08 : 0.09),
                                ]
                                : [
                                    Color.white.opacity(isActive ? 0.34 : 0.72),
                                    LiquidGlassTokens.aquaCeruleanLight.opacity(isActive ? 0.14 : 0.20),
                                ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: dark
                                        ? [
                                            Color.white.opacity(isActive ? 0.22 : 0.30),
                                            LiquidGlassTokens.aquaCeruleanLight.opacity(0.24),
                                        ]
                                        : [
                                            Color.white.opacity(isActive ? 0.65 : 0.96),
                                            LiquidGlassTokens.aquaCeruleanLight.opacity(0.42),
                                        ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.7
                            )
                            .allowsHitTesting(false)
                    )
                    .shadow(
                        color: Color.black.opacity(dark ? 0.18 : 0.05),
                        radius: 3.0,
                        y: 1.0
                    )
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? .none : LiquidGlassMotion.hoverEase, value: isActive)
    }
}
