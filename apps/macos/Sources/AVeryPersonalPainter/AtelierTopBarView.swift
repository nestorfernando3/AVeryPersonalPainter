import AVeryPersonalPainterCore
import SwiftUI

/// Museum-grade floating frosted-glass Top Studio Bar positioned cleanly clear of macOS traffic
/// lights. Owns document, history, layers, cotton support, zoom/rotation, reference panel, theme,
/// settings, and shortcuts — with zero duplication against the Studio Rail and exact popover anchoring.
struct AtelierTopBarView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme

    private var isRotated: Bool {
        abs(model.camera.rotationDegrees) >= 0.5
    }

    var body: some View {
        HStack(spacing: 8) {
            // Left Cluster: Document title + unsaved amber dot + Archivo dropdown + Undo/Redo
            documentMenuCluster
            undoRedoGroup

            verticalHairline

            // Center Cluster: Capas, Soporte, Interactive Zoom Menu & Rotation Reset Badge
            HStack(spacing: 5) {
                layersPill
                supportPill
                zoomMenuPill
                if isRotated {
                    rotationBadgePill
                        .transition(.scale(scale: 0.90).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.18), value: isRotated)

            verticalHairline

            // Right Cluster: Reference Image, Theme, Preferences (popover anchored here!), Shortcuts
            HStack(spacing: 5) {
                referenceImageButton
                themeToggleButton
                preferencesButton
                shortcutsButton
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .background(
            ZStack {
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                Capsule(style: .continuous)
                    .fill(AtelierPalette.glassTint(for: colorScheme))
            }
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(AtelierPalette.topEdgeSpecular(for: colorScheme), lineWidth: 0.85)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.12), radius: 18, y: 6)
        .opacity(model.isActivelyPainting ? 0.22 : 1.0)
        .allowsHitTesting(!model.isActivelyPainting)
        .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)
        .onChange(of: model.isActivelyPainting) { _, isPainting in
            if isPainting {
                model.dismissTransientPopoversForStroke()
            }
        }
    }

    private var verticalHairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.11))
            .frame(width: 0.75, height: 18)
    }

    // MARK: - Left Cluster

    private var documentMenuCluster: some View {
        Menu {
            Button("Nuevo pliego…") {
                model.isNewDocumentSheetOpen = true
            }
            Button("Abrir .avpp…") {
                StudioFilePanels.openAvppDocument(model: model)
            }
            Divider()
            Button("Guardar .avpp") {
                StudioFilePanels.saveAvppDocument(model: model, forceSaveAs: false)
            }
            Button("Guardar como…") {
                StudioFilePanels.saveAvppDocument(model: model, forceSaveAs: true)
            }
            Button("Volver a lo guardado") {
                StudioFilePanels.revertToSavedDocument(model: model)
            }
            .disabled(model.currentDocumentURL == nil || !model.hasUnsavedChanges)
            Divider()
            Button("Exportar imagen…") {
                model.isExportImageSheetOpen = true
            }
        } label: {
            HStack(spacing: 5.5) {
                if model.hasUnsavedChanges {
                    Circle()
                        .fill(AtelierPalette.amberUnsaved)
                        .frame(width: 6.5, height: 6.5)
                        .help("Cambios sin guardar")
                }
                Text(model.documentDisplayTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 180, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.0, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9.5)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.045), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.075), lineWidth: 0.7)
            )
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Archivo: Nuevo, Abrir, Guardar o Exportar")
    }

    private var undoRedoGroup: some View {
        HStack(spacing: 2) {
            topIconButton(
                symbol: "arrow.uturn.backward",
                disabled: !model.telemetry.canUndo,
                isActive: false,
                help: "Deshacer (⌘Z)"
            ) {
                model.undo()
            }
            topIconButton(
                symbol: "arrow.uturn.forward",
                disabled: !model.telemetry.canRedo,
                isActive: false,
                help: "Rehacer (⇧⌘Z)"
            ) {
                model.redo()
            }
        }
        .padding(.horizontal, 2)
        .background(Color.primary.opacity(0.04), in: Capsule())
    }

    // MARK: - Center Cluster (Layers, Support, Zoom)

    private var layersPill: some View {
        let isWetActive = model.telemetry.wetStatus == .wetActive
        let isWetPaused = model.telemetry.wetStatus == .wetPaused

        return Button {
            model.isLayersPopoverOpen.toggle()
        } label: {
            HStack(spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "square.3.layers.3d")
                        .font(.system(size: 10.5, weight: .semibold))
                    if isWetActive || isWetPaused {
                        Circle()
                            .fill(isWetActive ? AtelierPalette.ceruleanWet : AtelierPalette.amberUnsaved)
                            .frame(width: 5, height: 5)
                            .offset(x: 3.5, y: -2)
                    }
                }
                Text("Capas")
                    .font(.system(size: 10.5, weight: .medium))
                Text("\(model.telemetry.layerCount)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule()
                            .fill(model.isLayersPopoverOpen ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.07))
                    )
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                Capsule()
                    .fill(model.isLayersPopoverOpen ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.045))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        model.isLayersPopoverOpen ? Color.accentColor.opacity(0.50) : Color.primary.opacity(0.08),
                        lineWidth: 0.75
                    )
            )
            .foregroundStyle(model.isLayersPopoverOpen ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
        .help("Capas del soporte")
        .popover(isPresented: $model.isLayersPopoverOpen, arrowEdge: .bottom) {
            LayersPopoverView(model: model)
        }
    }

    private var supportPill: some View {
        Button {
            model.isSupportPopoverOpen.toggle()
        } label: {
            HStack(spacing: 5.5) {
                CottonPaperSwatchView(kind: model.supportKind, warmth: model.supportWarmth, cornerRadius: 3.5)
                    .frame(width: 14, height: 14)
                Text(model.supportKind.label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(model.isSupportPopoverOpen ? Color.accentColor : .primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                Capsule()
                    .fill(model.isSupportPopoverOpen ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.045))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        model.isSupportPopoverOpen ? Color.accentColor.opacity(0.50) : Color.primary.opacity(0.08),
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .help("Soporte de algodón y física")
        .popover(isPresented: $model.isSupportPopoverOpen, arrowEdge: .bottom) {
            SupportPopoverView(model: model)
        }
    }

    private var zoomMenuPill: some View {
        let zoomPercent = Int((Double(model.camera.zoom) * 100.0).rounded())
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
            HStack(spacing: 3.5) {
                Text("\(zoomPercent) %")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(model.camera.isDefault ? .secondary : .primary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8.5)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.045), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7)
            )
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Zoom y encuadre del pliego (⌘0 ajustar · ⌘1 tamaño real)")
    }

    private var rotationBadgePill: some View {
        Button {
            withAnimation(.snappy(duration: 0.18)) {
                model.resetRotation()
            }
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: "rotate.left")
                    .font(.system(size: 9, weight: .semibold))
                Text(String(format: "%.0f°", model.camera.rotationDegrees))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 4.5)
            .background(Color.accentColor.opacity(0.14), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.accentColor.opacity(0.40), lineWidth: 0.75)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Restablecer rotación del pliego a 0°")
    }

    // MARK: - Right Cluster (Reference, Theme, Preferences, Shortcuts)

    private var referenceImageButton: some View {
        topIconButton(
            symbol: "photo.on.rectangle.angled",
            disabled: false,
            isActive: model.isReferenceWindowOpen,
            help: "Imagen de referencia (⇧⌘R)"
        ) {
            model.openReferencePanel()
        }
    }

    private var themeToggleButton: some View {
        let isLight = model.studioTheme == .lightStone
        return topIconButton(
            symbol: isLight ? "moon.stars.fill" : "sun.max.fill",
            disabled: false,
            isActive: false,
            help: isLight ? "Cambiar a tema Oscuro neutro" : "Cambiar a tema Claro piedra"
        ) {
            withAnimation(.easeInOut(duration: 0.2)) {
                model.studioTheme = isLight ? .darkNeutral : .lightStone
            }
        }
    }

    private var preferencesButton: some View {
        topIconButton(
            symbol: "slider.horizontal.3",
            disabled: false,
            isActive: model.isPreferencesPopoverOpen,
            help: "Preferencias del estudio (⌘,)"
        ) {
            model.isPreferencesPopoverOpen.toggle()
        }
        .popover(isPresented: $model.isPreferencesPopoverOpen, arrowEdge: .bottom) {
            PreferencesPopoverView(model: model)
        }
    }

    private var shortcutsButton: some View {
        topIconButton(
            symbol: "questionmark.circle",
            disabled: false,
            isActive: model.isShortcutsGuideOpen,
            help: "Guía del estudio y atajos (⌘/)"
        ) {
            model.isShortcutsGuideOpen = true
        }
    }

    private func topIconButton(
        symbol: String,
        disabled: Bool,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .frame(width: 26, height: 24)
                .background(
                    Circle()
                        .fill(isActive ? Color.accentColor.opacity(0.16) : Color.clear)
                )
                .foregroundStyle(
                    disabled
                        ? Color.secondary.opacity(0.35)
                        : (isActive ? Color.accentColor : Color.primary)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }
}
