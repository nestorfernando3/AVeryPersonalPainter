import AVeryPersonalPainterCore
import SwiftUI

/// Museum-grade floating frosted-glass Top Studio Bar positioned cleanly clear of macOS traffic
/// lights, gently dimming to `0.22` opacity during active strokes and hiding in Focus mode (`Tab`).
struct AtelierTopBarView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            // Left Cluster: Document title + unsaved amber dot + Archivo dropdown
            documentMenuCluster

            verticalHairline

            // Center Cluster: Undo/Redo, Active Brush Pill, Secar (D), Vaso (W), Paleta (P)
            HStack(spacing: 5) {
                undoRedoGroup
                activeBrushPill
                dryButtonPill
                waterJarPill
                palettePill
            }

            verticalHairline

            // Right Cluster: Capas, Soporte, Zoom %, Tema, Atajos (?)
            HStack(spacing: 5) {
                layersPill
                supportPill
                zoomPill
                themeToggleButton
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
            Divider()
            Button("Exportar imagen…") {
                model.isExportImageSheetOpen = true
            }
        } label: {
            HStack(spacing: 6) {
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
                    .frame(maxWidth: 148, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.045), in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Archivo: Nuevo, Abrir, Guardar o Exportar")
    }

    // MARK: - Center Cluster

    private var undoRedoGroup: some View {
        HStack(spacing: 2) {
            topIconButton(
                symbol: "arrow.uturn.backward",
                disabled: !model.telemetry.canUndo,
                help: "Deshacer (⌘Z)"
            ) {
                model.undo()
            }
            topIconButton(
                symbol: "arrow.uturn.forward",
                disabled: !model.telemetry.canRedo,
                help: "Rehacer (⇧⌘Z)"
            ) {
                model.redo()
            }
        }
        .padding(.horizontal, 2)
        .background(Color.primary.opacity(0.04), in: Capsule())
    }

    private var activeBrushPill: some View {
        Button {
            model.toggleBrushGallery()
        } label: {
            HStack(spacing: 5.5) {
                Image(systemName: model.selectedTool.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(model.isBrushGalleryOpen ? Color.accentColor : .primary)
                Text(model.selectedTool.shortName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(model.isBrushGalleryOpen ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.055))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        model.isBrushGalleryOpen ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .help("Abrir Galería de Útiles (B)")
    }

    private var dryButtonPill: some View {
        let isWetActive = model.telemetry.wetStatus == .wetActive
        let isWetPaused = model.telemetry.wetStatus == .wetPaused
        let dotColor: Color = isWetActive
            ? AtelierPalette.ceruleanWet
            : (isWetPaused ? AtelierPalette.amberUnsaved : Color.secondary.opacity(0.35))

        return Button {
            model.dryInstantly()
        } label: {
            HStack(spacing: 5) {
                ZStack {
                    if isWetActive {
                        Circle()
                            .fill(AtelierPalette.ceruleanWet.opacity(0.30))
                            .frame(width: 11, height: 11)
                    }
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                }
                Text("Secar")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isWetActive ? AtelierPalette.ceruleanWet.opacity(0.11) : Color.primary.opacity(0.045))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isWetActive ? AtelierPalette.ceruleanWet.opacity(0.36) : Color.primary.opacity(0.08),
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .help("Secar capa al instante (D)")
    }

    private var waterJarPill: some View {
        Button {
            model.rinseBrush()
        } label: {
            HStack(spacing: 4.5) {
                Image(systemName: "drop.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(AtelierPalette.ceruleanWet)
                Text("Vaso")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.045), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .help("Enjuagar el útil en el vaso de agua (W)")
    }

    private var palettePill: some View {
        Button {
            model.togglePalette()
        } label: {
            HStack(spacing: 5.5) {
                Circle()
                    .fill(model.activeDisplayRecipeColor)
                    .frame(width: 13, height: 13)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.55), lineWidth: 0.8)
                    )
                    .shadow(color: model.activeDisplayRecipeColor.opacity(0.45), radius: 3)

                Text("Paleta")
                    .font(.system(size: 11, weight: model.isPaletteOpen ? .semibold : .medium))
                    .foregroundStyle(model.isPaletteOpen ? Color.accentColor : .primary)
            }
            .padding(.horizontal, 9.5)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(model.isPaletteOpen ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.045))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        model.isPaletteOpen ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .help("Mostrar u ocultar Paleta física y mesa de mezcla (P)")
    }

    // MARK: - Right Cluster

    private var layersPill: some View {
        Button {
            model.isLayersPopoverOpen.toggle()
        } label: {
            HStack(spacing: 4.5) {
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("\(model.telemetry.layerCount)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
            }
            .padding(.horizontal, 8.5)
            .padding(.vertical, 5)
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
    }

    private var supportPill: some View {
        Button {
            model.isSupportPopoverOpen.toggle()
        } label: {
            HStack(spacing: 5) {
                CottonPaperSwatchView(kind: model.supportKind, warmth: model.supportWarmth, cornerRadius: 3.5)
                    .frame(width: 14, height: 14)
                Text(model.supportKind.shortLabel)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 8.5)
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
    }

    private var zoomPill: some View {
        Button {
            model.resetCamera()
        } label: {
            Text("\(Int((Double(model.camera.zoom) * 100.0).rounded()))%")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(model.camera.isDefault ? .secondary : .primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.045), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Ajustar pliego a la ventana y restablecer rotación 0° (0)")
    }

    private var themeToggleButton: some View {
        let isLight = model.studioTheme == .lightStone
        return topIconButton(
            symbol: isLight ? "moon.stars.fill" : "sun.max.fill",
            disabled: false,
            help: isLight ? "Cambiar a tema Oscuro neutro" : "Cambiar a tema Claro piedra"
        ) {
            withAnimation(.easeInOut(duration: 0.2)) {
                model.studioTheme = isLight ? .darkNeutral : .lightStone
            }
        }
    }

    private var shortcutsButton: some View {
        topIconButton(
            symbol: "questionmark.circle",
            disabled: false,
            help: "Guía del estudio y atajos (⌘/)"
        ) {
            model.isShortcutsGuideOpen = true
        }
    }

    private func topIconButton(
        symbol: String,
        disabled: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .frame(width: 26, height: 24)
                .foregroundStyle(disabled ? Color.secondary.opacity(0.35) : Color.primary)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }
}
