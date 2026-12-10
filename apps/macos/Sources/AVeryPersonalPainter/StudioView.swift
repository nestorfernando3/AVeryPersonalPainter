import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Museum-calm, non-redundant native macOS Atelier Studio UI:
/// - Full-bleed Metal watercolor, gouache/ink & dry-media canvas framed cleanly via safe viewport insets
/// - Floating frosted-glass Top Studio Bar owning Document, Undo/Redo, Layers, Support, Zoom,
///   Reference Image, Theme, Preferences, and Shortcuts with direct popover anchoring
/// - Content-hugging 248 pt Floating Studio Rail owning ONLY painting controls: active pigment card,
///   active GPU brush showcase (with Dynamics popover + Gallery trigger), 6 customizable favorites,
///   contextual `AtelierSlider`s, and illustrated Vaso/Secar actions — zero duplication, zero dead space
/// - Artist-First wetness whisper pill by default (full developer Telemetry HUD opt-in only)
struct StudioView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme

    private var railOnRight: Bool {
        model.handedness.isRailOnRight
    }

    private var popoverEdge: Edge {
        railOnRight ? .leading : .trailing
    }

    private var computedSafeInsets: ViewportSafeInsetsModel {
        if model.isFocusMode {
            return .zero
        }
        return ViewportSafeInsetsModel(
            top: 56,
            left: railOnRight ? 16 : 272,
            bottom: 16,
            right: railOnRight ? 272 : 16
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let maxChromeHeight = max(proxy.size.height - 76, 320)

            ZStack {
                // Full-bleed Metal watercolor & dry-media surface
                CanvasRepresentable(model: model)
                    .ignoresSafeArea()

                // Floating Top Studio Bar (hidden in Focus mode, dimmed during active strokes)
                if !model.isFocusMode {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            Spacer(minLength: 78)
                            AtelierTopBarView(model: model)
                            Spacer(minLength: 18)
                        }
                        .padding(.top, 10)
                        Spacer(minLength: 0)
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Floating Studio Rail + Visual Brush Gallery / Collapsible Physical Palette
                if !model.isFocusMode {
                    studioChromeLayer(maxChromeHeight: maxChromeHeight)
                        .transition(
                            .move(edge: railOnRight ? .trailing : .leading)
                                .combined(with: .opacity)
                        )
                } else {
                    focusModeExitHint
                }

                // Opposite-corner camera transform badge (when rotated/mirrored, or in Focus mode)
                if !model.camera.isDefault && (model.isFocusMode || abs(model.camera.rotationDegrees) >= 0.5 || model.camera.flipX) {
                    VStack {
                        HStack {
                            if !railOnRight { Spacer() }
                            ViewportStatusPill(model: model)
                                .padding(.top, model.isFocusMode ? 14 : 58)
                                .padding(railOnRight ? .leading : .trailing, 16)
                            if railOnRight { Spacer() }
                        }
                        Spacer()
                    }
                    .opacity(model.isActivelyPainting ? 0.28 : 1.0)
                    .allowsHitTesting(!model.isActivelyPainting)
                    .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)
                }

                // Top-center recovery banner & quiet studio toast (positioned neatly beneath Top Bar)
                if model.isRecoveryBannerVisible || model.toast != nil {
                    VStack(spacing: 8) {
                        if model.isRecoveryBannerVisible {
                            recoveryBanner
                                .opacity(model.isActivelyPainting ? 0.28 : 1.0)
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
                    .padding(.top, model.isFocusMode ? 14 : 58)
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

                // Bottom opposite-corner HUD: Technical Telemetry (opt-in) OR serene Artist Wetness Whisper
                if !model.isFocusMode {
                    if model.showTelemetryHUD {
                        bottomOppositeCorner {
                            TelemetryHUDView(model: model)
                        }
                        .opacity(model.isActivelyPainting ? 0.26 : 0.96)
                        .allowsHitTesting(false)
                        .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)
                    } else if model.telemetry.wetStatus != .dry || model.isActivelyPainting {
                        bottomOppositeCorner {
                            ArtistWetnessWhisperPill(model: model)
                        }
                        .opacity(model.isActivelyPainting ? 0.58 : 0.92)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .animation(.easeOut(duration: 0.18), value: model.isActivelyPainting)
                        .animation(.easeOut(duration: 0.20), value: model.telemetry.wetStatus)
                    }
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
        .frame(minWidth: 1020, minHeight: 680)
        .preferredColorScheme(model.studioTheme.colorScheme)
        .onAppear {
            model.updateViewportSafeInsets(computedSafeInsets)
        }
        .onChange(of: computedSafeInsets) { _, nextInsets in
            model.updateViewportSafeInsets(nextInsets)
        }
        .sheet(isPresented: $model.isNewDocumentSheetOpen) {
            NewDocumentSheet(model: model, isPresented: $model.isNewDocumentSheetOpen)
        }
        .sheet(isPresented: $model.isExportImageSheetOpen) {
            ExportImageSheet(model: model, isPresented: $model.isExportImageSheetOpen)
        }
        .sheet(isPresented: $model.isShortcutsGuideOpen) {
            ShortcutsGuideView(isPresented: $model.isShortcutsGuideOpen)
        }
    }

    private func bottomOppositeCorner<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack {
            Spacer()
            HStack {
                if !railOnRight { Spacer() }
                content()
                    .padding(railOnRight ? .leading : .trailing, 16)
                    .padding(.bottom, 14)
                if railOnRight { Spacer() }
            }
        }
    }

    // MARK: - Floating Rail, Brush Gallery & Porcelain Palette Assembly

    private func studioChromeLayer(maxChromeHeight: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if railOnRight {
                Spacer(minLength: 0)

                if model.isBrushGalleryOpen {
                    BrushGalleryView(model: model, maxAvailableHeight: maxChromeHeight)
                        .padding(.top, 58)
                        .padding(.bottom, 16)
                        .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                        .allowsHitTesting(!model.isActivelyPainting)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else if model.isPaletteOpen {
                    PhysicalPaletteView(model: model, maxAvailableHeight: maxChromeHeight)
                        .padding(.top, 58)
                        .padding(.bottom, 16)
                        .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                        .allowsHitTesting(!model.isActivelyPainting)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }

                studioRail(maxHeight: maxChromeHeight)
                    .padding(.trailing, 14)
                    .padding(.top, 58)
                    .padding(.bottom, 16)
                    .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                    .allowsHitTesting(!model.isActivelyPainting)
            } else {
                studioRail(maxHeight: maxChromeHeight)
                    .padding(.leading, 14)
                    .padding(.top, 58)
                    .padding(.bottom, 16)
                    .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                    .allowsHitTesting(!model.isActivelyPainting)

                if model.isBrushGalleryOpen {
                    BrushGalleryView(model: model, maxAvailableHeight: maxChromeHeight)
                        .padding(.top, 58)
                        .padding(.bottom, 16)
                        .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                        .allowsHitTesting(!model.isActivelyPainting)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                } else if model.isPaletteOpen {
                    PhysicalPaletteView(model: model, maxAvailableHeight: maxChromeHeight)
                        .padding(.top, 58)
                        .padding(.bottom, 16)
                        .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                        .allowsHitTesting(!model.isActivelyPainting)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }

                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: railOnRight ? .topTrailing : .topLeading)
        .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)
        .animation(.snappy(duration: 0.22), value: model.isPaletteOpen)
        .animation(.snappy(duration: 0.22), value: model.isBrushGalleryOpen)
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
        .opacity(model.isActivelyPainting ? 0.14 : 0.72)
        .allowsHitTesting(!model.isActivelyPainting)
        .animation(.easeOut(duration: 0.16), value: model.isActivelyPainting)
    }

    // MARK: - Content-Hugging 248 pt Floating Atelier Rail (Zero Dead Space, Only Painting Controls)

    private var railContent: some View {
        VStack(alignment: .leading, spacing: 13) {
            activePigmentCard
            hairlineDivider
            activeBrushShowcaseSection
            hairlineDivider
            contextualSlidersSection
            hairlineDivider
            tactileWaterAndDrySection
        }
        .padding(14)
        .frame(width: 248)
    }

    private func studioRail(maxHeight: CGFloat) -> some View {
        ViewThatFits(in: .vertical) {
            railContent
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.vertical, showsIndicators: false) {
                railContent
            }
            .frame(width: 248, height: maxHeight)
        }
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(AtelierPalette.glassTint(for: colorScheme))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AtelierPalette.topEdgeSpecular(for: colorScheme), lineWidth: 0.9)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.15), radius: 24, y: 10)
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.75)
    }

    // MARK: - 1. Active Pigment & Palette Card (P)

    private var activePigmentCard: some View {
        Button {
            model.togglePalette()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 11) {
                    ZStack {
                        // Subtle concentric water-moisture halo proportional to brushWater
                        Circle()
                            .stroke(
                                AngularGradient(
                                    colors: [
                                        AtelierPalette.ceruleanWet.opacity(Double(0.22 + 0.68 * model.brushWater)),
                                        AtelierPalette.ceruleanLight.opacity(Double(0.18 + 0.56 * model.brushWater)),
                                        AtelierPalette.ceruleanWet.opacity(Double(0.22 + 0.68 * model.brushWater)),
                                    ],
                                    center: .center
                                ),
                                lineWidth: 2.5
                            )
                            .frame(width: 44, height: 44)

                        // Luminous pigment orb
                        Circle()
                            .fill(model.activeDisplayRecipeColor)
                            .frame(width: 34, height: 34)
                            .overlay(
                                Circle()
                                    .fill(
                                        RadialGradient(
                                            colors: [Color.white.opacity(0.32), Color.clear],
                                            center: UnitPoint(x: 0.30, y: 0.25),
                                            startRadius: 1,
                                            endRadius: 18
                                        )
                                    )
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.38), lineWidth: 0.85)
                            )
                            .shadow(color: model.activeDisplayRecipeColor.opacity(0.36), radius: 5, y: 1.5)

                        if model.activeRecipe.isCleanWater {
                            Image(systemName: "drop.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(AtelierPalette.ceruleanWet)
                        }
                    }

                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(alignment: .top, spacing: 4) {
                            Text(model.activeRecipeTitle)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 2)
                            Text("P")
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(model.isPaletteOpen ? Color.accentColor : .secondary)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule()
                                        .fill(model.isPaletteOpen ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                                )
                        }

                        Text(model.activeRecipeSubtitle)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                // Compact top pigment pills when mixing multiple pigments
                let comps = model.activeRecipe.topComponents
                if !model.activeRecipe.isCleanWater && comps.count > 1 {
                    HStack(spacing: 5) {
                        ForEach(comps.prefix(3), id: \.slot) { comp in
                            if let meta = model.pigmentMetadata(forSlot: comp.slot) {
                                HStack(spacing: 3.5) {
                                    Circle()
                                        .fill(meta.swatchColor)
                                        .frame(width: 6.5, height: 6.5)
                                    Text("\(meta.code) \(Int((comp.fraction * 100).rounded()))%")
                                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                                        .monospacedDigit()
                                }
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.055), in: Capsule())
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(9.5)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(model.isPaletteOpen ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        model.isPaletteOpen ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.085),
                        lineWidth: model.isPaletteOpen ? 1.1 : 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .help("Abrir o cerrar la Paleta física y mesa de mezcla (P)")
    }

    // MARK: - 2. Active Brush Showcase Card (with Dynamics Popover + Gallery) & 6 Customizable Favorites

    private var activeBrushShowcaseSection: some View {
        let strokeAccent = model.selectedTool.isDryMedia
            ? Color(.displayP3, red: 0.22, green: 0.22, blue: 0.24, opacity: 1.0)
            : (model.activeRecipe.isCleanWater ? AtelierPalette.ceruleanWet : model.activeDisplayRecipeColor)
        let isToolModified = model.isToolModifiedFromDefault(model.selectedTool)

        return VStack(alignment: .leading, spacing: 9) {
            // Active Brush Showcase Card with Header Icon Pills (Dinámica & Galería B)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5.5) {
                    ToolGlyph(
                        tool: model.selectedTool,
                        size: 16,
                        tint: model.isBrushGalleryOpen ? Color.accentColor : nil
                    )
                    .foregroundStyle(model.isBrushGalleryOpen ? Color.accentColor : .primary)

                    Text(model.selectedTool.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)

                    Spacer(minLength: 2)

                    // Dinámica popover trigger anchored directly on this pill (5 pt dot when tool modified)
                    Button {
                        model.isBrushDynamicsPopoverOpen.toggle()
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "slider.vertical.3")
                                .font(.system(size: 9.5, weight: .semibold))
                                .frame(width: 22, height: 19)
                                .background(
                                    Capsule()
                                        .fill(
                                            model.isBrushDynamicsPopoverOpen || isToolModified
                                                ? Color.accentColor.opacity(0.18)
                                                : Color.primary.opacity(0.06)
                                        )
                                )
                                .foregroundStyle(
                                    model.isBrushDynamicsPopoverOpen || isToolModified
                                        ? Color.accentColor
                                        : .secondary
                                )
                            if isToolModified {
                                Circle()
                                    .fill(Color.accentColor)
                                    .frame(width: 5, height: 5)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(
                                                colorScheme == .dark ? Color.black.opacity(0.55) : Color.white.opacity(0.85),
                                                lineWidth: 0.75
                                            )
                                    )
                                    .offset(x: -0.5, y: 0.5)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(
                        isToolModified
                            ? "Dinámica y curva de presión (útil ajustado · clic para afinar o restablecer)"
                            : "Dinámica del útil y curva de presión"
                    )
                    .popover(isPresented: $model.isBrushDynamicsPopoverOpen, arrowEdge: popoverEdge) {
                        BrushDynamicsPopoverView(model: model)
                    }

                    // Galería (B) trigger pill
                    Button {
                        model.toggleBrushGallery()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "square.grid.2x2")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("B")
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        }
                        .foregroundStyle(model.isBrushGalleryOpen ? Color.accentColor : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule()
                                .fill(model.isBrushGalleryOpen ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Explorar los 18 útiles pictóricos en la Galería (B)")
                }

                // Tappable GPU stroke strip + full 2-line wrap subtitle (NEVER truncated with ...)
                Button {
                    model.toggleBrushGallery()
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        BrushStrokePreviewStrip(
                            tool: model.selectedTool,
                            previewImage: model.brushPreviews[model.selectedTool],
                            accentColor: strokeAccent,
                            height: 40,
                            cornerRadius: 8.5
                        )

                        Text(model.selectedTool.subtitle)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .buttonStyle(.plain)
                .help("Abrir Galería de 18 útiles (B)")
            }
            .padding(8.5)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(model.isBrushGalleryOpen ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        model.isBrushGalleryOpen ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.085),
                        lineWidth: model.isBrushGalleryOpen ? 1.1 : 0.75
                    )
            )

            // Customizable 6-Favorite Studio Dock (keys 1..6)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("FAVORITOS")
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button {
                        model.toggleBrushGallery()
                    } label: {
                        Text("Ver 18 útiles →")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 5),
                        GridItem(.flexible(), spacing: 5),
                        GridItem(.flexible(), spacing: 5),
                    ],
                    spacing: 5
                ) {
                    ForEach(Array(model.favoriteTools.enumerated()), id: \.element.id) { idx, tool in
                        favoriteToolChip(tool, shortcutDigit: idx + 1)
                    }
                }
            }

            if model.stylusEraserActive {
                HStack(spacing: 6) {
                    ToolGlyph(
                        tool: model.currentMedium == .graphite ? .kneadedEraser : .absorbentSponge,
                        size: 14,
                        tint: .orange
                    )
                    Text(model.currentMedium == .graphite ? "Borrador moldeable" : "Esponja porosa")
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

    private func favoriteToolChip(_ tool: ToolChoice, shortcutDigit: Int) -> some View {
        let active = model.selectedTool == tool && !model.stylusEraserActive
        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.selectTool(tool)
        } label: {
            VStack(spacing: 3) {
                HStack(spacing: 2) {
                    Spacer(minLength: 0)
                    ToolGlyph(tool: tool, size: 16)
                    Spacer(minLength: 0)
                }
                .overlay(alignment: .topTrailing) {
                    Text("\(shortcutDigit)")
                        .font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(active ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.55))
                }

                Text(tool.compactChipLabel)
                    .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.74)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(active ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        active ? Color.accentColor.opacity(0.62) : Color.primary.opacity(0.075),
                        lineWidth: active ? 1.05 : 0.7
                    )
            )
            .foregroundStyle(active ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
        .help("\(tool.name) (tecla \(shortcutDigit))")
    }

    // MARK: - 3. Contextual Bespoke Atelier Sliders

    private var contextualSlidersSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            if !model.selectedTool.isDryMedia {
                AtelierSlider(
                    title: "Tamaño",
                    valueText: "\(Int(model.brushSize.rounded())) px",
                    value: Binding(
                        get: { Double(model.brushSize) },
                        set: { model.brushSize = Float($0) }
                    ),
                    range: Double(model.selectedTool.minSize)...Double(model.selectedTool.maxSize),
                    style: .ink
                )

                AtelierSlider(
                    title: "Agua / Humedad",
                    valueText: "\(Int((model.brushWater * 100.0).rounded()))%",
                    value: Binding(
                        get: { Double(model.brushWater) },
                        set: { model.brushWater = Float($0) }
                    ),
                    range: 0.0...1.0,
                    style: .water,
                    isDisabled: !model.selectedTool.usesWater
                )

                AtelierSlider(
                    title: "Carga",
                    valueText: "\(Int((model.brushLoad * 100.0).rounded()))%",
                    value: Binding(
                        get: { Double(model.brushLoad) },
                        set: { model.brushLoad = Float($0) }
                    ),
                    range: 0.0...1.0,
                    style: .pigment(model.activeDisplayRecipeColor),
                    isDisabled: !model.selectedTool.usesPigmentLoad
                )
            } else {
                AtelierSlider(
                    title: "Tamaño / Punta",
                    valueText: "\(Int(model.brushSize.rounded())) px",
                    value: Binding(
                        get: { Double(model.brushSize) },
                        set: { model.brushSize = Float($0) }
                    ),
                    range: Double(model.selectedTool.minSize)...Double(model.selectedTool.maxSize),
                    style: .ink
                )

                // Crisp 5-grade dry media selector (row 1: 2H / 2B / 6B; row 2: Carbón / Borrador — zero truncation!)
                VStack(spacing: 4.5) {
                    HStack(spacing: 4.5) {
                        ForEach([ToolChoice.graphite2H, .graphite2B, .graphite6B]) { tool in
                            dryToolChip(tool)
                        }
                    }
                    HStack(spacing: 4.5) {
                        ForEach([ToolChoice.willowCharcoal, .kneadedEraser]) { tool in
                            dryToolChip(tool)
                        }
                    }
                }

                Text(dryMediaNote)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func dryToolChip(_ tool: ToolChoice) -> some View {
        let active = model.selectedTool == tool
        return Button {
            model.selectTool(tool)
        } label: {
            HStack(spacing: 3.5) {
                ToolGlyph(tool: tool, size: 12.5)
                Text(tool.compactChipLabel)
                    .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 3)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(active ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(
                        active ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.07),
                        lineWidth: 0.75
                    )
            )
            .foregroundStyle(active ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
        .help(tool.name)
    }

    private var dryMediaNote: String {
        switch model.selectedTool {
        case .kneadedEraser:
            return "Borrador moldeable · levanta solo grafito y carboncillo secos"
        case .willowCharcoal:
            return "Carboncillo de sauce · negro mate profundo que muerde el grano"
        default:
            return "Grafito insoluble bajo veladuras · bruñido satinado por presión"
        }
    }

    // MARK: - 4. Tactile Vaso (W) & Secar (D) Illustrated Buttons

    private var tactileWaterAndDrySection: some View {
        let isWetActive = model.telemetry.wetStatus == .wetActive
        let isWetPaused = model.telemetry.wetStatus == .wetPaused
        let isWet = isWetActive || isWetPaused

        return HStack(spacing: 6) {
            Button {
                model.rinseBrush()
            } label: {
                HStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        AtelierPalette.ceruleanLight.opacity(0.85),
                                        AtelierPalette.ceruleanWet.opacity(0.35),
                                    ],
                                    center: UnitPoint(x: 0.32, y: 0.28),
                                    startRadius: 1,
                                    endRadius: 12
                                )
                            )
                            .frame(width: 20, height: 20)
                        Image(systemName: "drop.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(AtelierPalette.ceruleanWet)
                    }

                    Text("Vaso")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 0)

                    Text("W")
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.085), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .help("Enjuagar el útil en el vaso de agua (W)")

            Button {
                model.dryInstantly()
            } label: {
                HStack(spacing: 6) {
                    ZStack(alignment: .topTrailing) {
                        ZStack {
                            Circle()
                                .fill(
                                    isWetActive
                                        ? AtelierPalette.ceruleanWet.opacity(0.18)
                                        : (isWetPaused ? AtelierPalette.amberUnsaved.opacity(0.18) : Color.primary.opacity(0.06))
                                )
                                .frame(width: 20, height: 20)
                            Image(systemName: "wind")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(
                                    isWetActive
                                        ? AtelierPalette.ceruleanWet
                                        : (isWetPaused ? AtelierPalette.amberUnsaved : .secondary)
                                )
                        }

                        if isWet {
                            ZStack {
                                if isWetActive {
                                    Circle()
                                        .fill(AtelierPalette.ceruleanWet.opacity(0.35))
                                        .frame(width: 9, height: 9)
                                }
                                Circle()
                                    .fill(isWetActive ? AtelierPalette.ceruleanWet : AtelierPalette.amberUnsaved)
                                    .frame(width: 5, height: 5)
                            }
                            .offset(x: 2.5, y: -2)
                        }
                    }

                    Text("Secar")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 0)

                    Text("D")
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            isWetActive
                                ? AtelierPalette.ceruleanWet.opacity(0.09)
                                : (isWetPaused ? AtelierPalette.amberUnsaved.opacity(0.09) : Color.primary.opacity(0.045))
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            isWetActive
                                ? AtelierPalette.ceruleanWet.opacity(0.38)
                                : (isWetPaused ? AtelierPalette.amberUnsaved.opacity(0.38) : Color.primary.opacity(0.085)),
                            lineWidth: 0.75
                        )
                )
            }
            .buttonStyle(.plain)
            .help("Secar capa al instante (D / ⌘D)")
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
