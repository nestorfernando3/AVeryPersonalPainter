import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Coalescing Liquid Glass Top Studio Bar positioned cleanly clear of macOS traffic lights.
/// Organizes document/history, layers/support/zoom (+ dynamic coalescing rotation droplet),
/// and studio utilities into 3 native `GlassEffectContainer` capsules with zero duplication
/// against the Studio Rail and exact popover anchoring.
struct AtelierTopBarView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var topBarNamespace

    private var isRotated: Bool {
        abs(model.camera.rotationDegrees) >= 0.5
    }

    var body: some View {
        LiquidGlassContainer(spacing: 10) {
            HStack(spacing: 8) {
                // Island 1: Document title + unsaved amber dot + Archivo dropdown + Undo/Redo
                HStack(spacing: 5) {
                    documentMenuCluster
                    LiquidGlassDivider(.vertical(height: 16))
                    undoRedoGroup
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4.5)
                .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 16, shadowY: 6)
                .liquidGlassID("topBarDocument", in: topBarNamespace)

                // Island 2: Capas, Soporte & Interactive Zoom Menu
                HStack(spacing: 4.5) {
                    layersPill
                    supportPill
                    zoomMenuPill
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4.5)
                .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 16, shadowY: 6)
                .liquidGlassID("topBarCanvas", in: topBarNamespace)

                // Dynamic Coalescing Rotation Droplet (buds out of the glass bar when rotated != 0°)
                if isRotated {
                    rotationBadgePill
                        .liquidGlassID("topBarRotation", in: topBarNamespace, transition: .materialize)
                        .transition(.scale(scale: 0.86).combined(with: .opacity))
                }

                // Island 3: Reference Image, Theme, Preferences (popover anchored here!), Shortcuts
                HStack(spacing: 3) {
                    referenceImageButton
                    themeToggleButton
                    preferencesButton
                    shortcutsButton
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4.5)
                .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 16, shadowY: 6)
                .liquidGlassID("topBarUtilities", in: topBarNamespace)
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

    // MARK: - Island 1: Document & History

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
                        .shadow(color: AtelierPalette.amberUnsaved.opacity(0.45), radius: 3)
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
            .padding(.vertical, 4.5)
            .background(innerCapsuleFill(isActive: false))
            .overlay(innerCapsuleStroke(isActive: false))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.97))
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Archivo: Nuevo, Abrir, Guardar o Exportar")
    }

    private var undoRedoGroup: some View {
        HStack(spacing: 1.5) {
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
    }

    // MARK: - Island 2: Layers, Cotton Support, Zoom & Rotation

    private var layersPill: some View {
        let isWetActive = model.telemetry.wetStatus == .wetActive
        let isWetPaused = model.telemetry.wetStatus == .wetPaused
        let active = model.isLayersPopoverOpen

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
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule()
                            .fill(active ? Color.accentColor.opacity(0.22) : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.07))
                    )
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(innerCapsuleFill(isActive: active))
            .overlay(innerCapsuleStroke(isActive: active))
            .foregroundStyle(active ? LiquidGlassTokens.accentForeground(for: colorScheme) : .primary)
            .contentShape(Capsule())
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
        .help("Capas del soporte")
        .popover(isPresented: $model.isLayersPopoverOpen, arrowEdge: .bottom) {
            LayersPopoverView(model: model)
        }
    }

    private var supportPill: some View {
        let active = model.isSupportPopoverOpen
        return Button {
            model.isSupportPopoverOpen.toggle()
        } label: {
            HStack(spacing: 5.5) {
                // Color-faithful Display P3 cotton paper swatch (untouched by glass tint)
                CottonPaperSwatchView(kind: model.supportKind, warmth: model.supportWarmth, cornerRadius: 3.5)
                    .frame(width: 14, height: 14)
                Text(model.supportKind.label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(active ? LiquidGlassTokens.accentForeground(for: colorScheme) : .primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(innerCapsuleFill(isActive: active))
            .overlay(innerCapsuleStroke(isActive: active))
            .contentShape(Capsule())
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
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
            .padding(.vertical, 4.5)
            .background(innerCapsuleFill(isActive: false))
            .overlay(innerCapsuleStroke(isActive: false))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Zoom y encuadre del pliego (⌘0 ajustar · ⌘1 tamaño real)")
    }

    private var rotationBadgePill: some View {
        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : LiquidGlassMotion.lensSpring) {
                model.resetRotation()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "rotate.left")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(String(format: "%.0f°", model.camera.rotationDegrees))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
            }
            .foregroundStyle(LiquidGlassTokens.accentForeground(for: colorScheme))
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .contentShape(Capsule())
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

    // MARK: - Island 3: Reference, Theme, Preferences, Shortcuts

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
            withAnimation(.easeInOut(duration: 0.22)) {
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
                        .fill(
                            isActive
                                ? Color.accentColor.opacity(colorScheme == .dark ? 0.26 : 0.16)
                                : Color.clear
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            isActive ? Color.accentColor.opacity(0.45) : Color.clear,
                            lineWidth: 0.75
                        )
                )
                .foregroundStyle(
                    disabled
                        ? Color.secondary.opacity(0.35)
                        : (isActive ? LiquidGlassTokens.accentForeground(for: colorScheme) : Color.primary)
                )
                .contentShape(Circle())
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
        .disabled(disabled)
        .help(help)
    }

    // MARK: - Inner Pill Specular Styling (Zero Double-Blur Inside Glass Islands)

    private func innerCapsuleFill(isActive: Bool) -> some View {
        Capsule(style: .continuous)
            .fill(
                LiquidGlassTokens.innerCardFill(
                    for: colorScheme,
                    isSelected: isActive,
                    accent: .accentColor
                )
            )
    }

    private func innerCapsuleStroke(isActive: Bool) -> some View {
        Capsule(style: .continuous)
            .strokeBorder(
                LiquidGlassTokens.bezelRim(
                    for: colorScheme,
                    accent: .accentColor,
                    isSelected: isActive
                ),
                lineWidth: isActive ? 0.95 : 0.65
            )
            .allowsHitTesting(false)
    }
}
