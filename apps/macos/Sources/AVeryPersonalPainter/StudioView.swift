import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Museum-calm, non-redundant native macOS Liquid Glass Atelier Studio UI:
/// - Full-bleed Metal watercolor, gouache/ink & dry-media canvas framed cleanly via safe viewport insets
/// - Coalescing Liquid Glass Top Studio Bar owning Document, Undo/Redo, Layers, Support, Zoom,
///   Reference Image, Theme, Preferences, and Shortcuts with direct popover anchoring
/// - Content-hugging 248 pt Floating Liquid Glass Studio Rail owning ONLY painting controls: active
///   pigment card, active GPU brush showcase (with Dynamics popover + Gallery trigger), 6 customizable
///   favorites, refractive `AtelierSlider`s, and illustrated Vaso/Secar actions — zero duplication
/// - Artist-First Liquid Glass wetness whisper pill by default (full developer Telemetry HUD opt-in)
struct StudioView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var chromeNamespace
    @Namespace private var bannerNamespace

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
                // Full-bleed Metal watercolor & dry-media surface (100 % Display P3 color-faithful)
                CanvasRepresentable(model: model)
                    .ignoresSafeArea()

                // Floating Coalescing Liquid Glass Top Studio Bar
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

                // Floating Liquid Glass Studio Rail + Visual Brush Gallery / Physical Palette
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
                    .animation(LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
                }

                // Recovery banner & quiet studio toast (glides cleanly to bottom-center when Palette/Gallery is open so headers never overlap)
                if model.isRecoveryBannerVisible || model.toast != nil {
                    let secondaryPanelOpen = !model.isFocusMode && (model.isPaletteOpen || model.isBrushGalleryOpen)
                    LiquidGlassContainer(spacing: 8) {
                        VStack(spacing: 8) {
                            if secondaryPanelOpen { Spacer() }

                            if model.isRecoveryBannerVisible {
                                recoveryBanner
                                    .liquidGlassID("recoveryBanner", in: bannerNamespace, transition: .materialize)
                                    .opacity(model.isActivelyPainting ? 0.28 : 1.0)
                                    .allowsHitTesting(!model.isActivelyPainting)
                                    .transition(.move(edge: secondaryPanelOpen ? .bottom : .top).combined(with: .opacity))
                            }

                            if let toast = model.toast {
                                toastPill(toast)
                                    .liquidGlassID("studioToast", in: bannerNamespace, transition: .materialize)
                                    .allowsHitTesting(false)
                                    .transition(.move(edge: secondaryPanelOpen ? .bottom : .top).combined(with: .opacity))
                            }

                            if !secondaryPanelOpen { Spacer() }
                        }
                    }
                    .padding(.top, secondaryPanelOpen ? 0 : (model.isFocusMode ? 14 : 58))
                    .padding(.bottom, secondaryPanelOpen ? 16 : 0)
                    .animation(.easeOut(duration: 0.18), value: model.isRecoveryBannerVisible)
                    .animation(LiquidGlassMotion.morphSpring, value: secondaryPanelOpen)
                    .animation(LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
                }

                // Spring-loaded Option+drag live Size & Water Liquid Glass HUD pill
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
                        .animation(LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
                    } else if model.telemetry.wetStatus != .dry || model.isActivelyPainting {
                        bottomOppositeCorner {
                            ArtistWetnessWhisperPill(model: model)
                        }
                        .opacity(model.isActivelyPainting ? 0.58 : 0.94)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .animation(.easeOut(duration: 0.18), value: model.isActivelyPainting)
                        .animation(.easeOut(duration: 0.20), value: model.telemetry.wetStatus)
                    }
                }

                // Coalescing Liquid Glass Radial Quick Menu (stylus barrel / secondary button)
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

    // MARK: - Floating Liquid Glass Rail, Brush Gallery & Porcelain Palette Assembly

    private func studioChromeLayer(maxChromeHeight: CGFloat) -> some View {
        LiquidGlassContainer(spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                if railOnRight {
                    Spacer(minLength: 0)

                    if model.isBrushGalleryOpen {
                        BrushGalleryView(model: model, maxAvailableHeight: maxChromeHeight)
                            .liquidGlassID("studioSecondaryPanel", in: chromeNamespace, transition: .materialize)
                            .padding(.top, 58)
                            .padding(.bottom, 16)
                            .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                            .allowsHitTesting(!model.isActivelyPainting)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if model.isPaletteOpen {
                        PhysicalPaletteView(model: model, maxAvailableHeight: maxChromeHeight)
                            .liquidGlassID("studioSecondaryPanel", in: chromeNamespace, transition: .materialize)
                            .padding(.top, 58)
                            .padding(.bottom, 16)
                            .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                            .allowsHitTesting(!model.isActivelyPainting)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }

                    studioRail(maxHeight: maxChromeHeight)
                        .liquidGlassID("studioRail", in: chromeNamespace)
                        .padding(.trailing, 14)
                        .padding(.top, 58)
                        .padding(.bottom, 16)
                        .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                        .allowsHitTesting(!model.isActivelyPainting)
                } else {
                    studioRail(maxHeight: maxChromeHeight)
                        .liquidGlassID("studioRail", in: chromeNamespace)
                        .padding(.leading, 14)
                        .padding(.top, 58)
                        .padding(.bottom, 16)
                        .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                        .allowsHitTesting(!model.isActivelyPainting)

                    if model.isBrushGalleryOpen {
                        BrushGalleryView(model: model, maxAvailableHeight: maxChromeHeight)
                            .liquidGlassID("studioSecondaryPanel", in: chromeNamespace, transition: .materialize)
                            .padding(.top, 58)
                            .padding(.bottom, 16)
                            .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                            .allowsHitTesting(!model.isActivelyPainting)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    } else if model.isPaletteOpen {
                        PhysicalPaletteView(model: model, maxAvailableHeight: maxChromeHeight)
                            .liquidGlassID("studioSecondaryPanel", in: chromeNamespace, transition: .materialize)
                            .padding(.top, 58)
                            .padding(.bottom, 16)
                            .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                            .allowsHitTesting(!model.isActivelyPainting)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }

                    Spacer(minLength: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: railOnRight ? .topTrailing : .topLeading)
        .animation(LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
        .animation(reduceMotion ? .easeOut(duration: 0.14) : LiquidGlassMotion.morphSpring, value: model.isPaletteOpen)
        .animation(reduceMotion ? .easeOut(duration: 0.14) : LiquidGlassMotion.morphSpring, value: model.isBrushGalleryOpen)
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
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                }
                .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
                .liquidGlassCapsule(tone: .regular, interactive: true, shadowRadius: 12, shadowY: 4)
                .padding(railOnRight ? .trailing : .leading, 14)
                .padding(.top, 38)
                if !railOnRight { Spacer() }
            }
            Spacer()
        }
        .opacity(model.isActivelyPainting ? 0.14 : 0.84)
        .allowsHitTesting(!model.isActivelyPainting)
        .animation(LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
    }

    // MARK: - Content-Hugging 248 pt Floating Liquid Glass Atelier Rail

    private var railContent: some View {
        VStack(alignment: .leading, spacing: 13) {
            activePigmentCard
            LiquidGlassDivider(.horizontal)
            activeBrushShowcaseSection
            LiquidGlassDivider(.horizontal)
            contextualSlidersSection
            LiquidGlassDivider(.horizontal)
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
        .liquidGlassPanel(cornerRadius: 22, tone: .regular, interactive: false, shadowRadius: 26, shadowY: 12)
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

                        // Pure Display P3 pigment orb (untouched by glass tint/refraction)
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
                                    .strokeBorder(Color.white.opacity(0.42), lineWidth: 0.85)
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
                            LiquidGlassKeycap(text: "P", isActive: model.isPaletteOpen)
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
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.055))
                                )
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(9.5)
            .liquidGlassCard(cornerRadius: 14, isSelected: model.isPaletteOpen, accent: .accentColor)
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.975))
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
                        let highlighted = model.isBrushDynamicsPopoverOpen || isToolModified
                        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "slider.vertical.3")
                                .font(.system(size: 9.5, weight: .semibold))
                                .frame(width: 23, height: 19)
                                .background(
                                    Capsule()
                                        .fill(
                                            highlighted
                                                ? Color.accentColor.opacity(colorScheme == .dark ? 0.28 : 0.16)
                                                : (colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055))
                                        )
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            highlighted
                                                ? accentFg.opacity(0.55)
                                                : (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.75)),
                                            lineWidth: 0.65
                                        )
                                )
                                .foregroundStyle(highlighted ? accentFg : .secondary)
                            if isToolModified {
                                Circle()
                                    .fill(accentFg)
                                    .frame(width: 5, height: 5)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(
                                                colorScheme == .dark ? Color.black.opacity(0.55) : Color.white.opacity(0.90),
                                                lineWidth: 0.75
                                            )
                                    )
                                    .offset(x: -0.5, y: 0.5)
                            }
                        }
                    }
                    .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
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
                        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)
                        HStack(spacing: 3) {
                            Image(systemName: "square.grid.2x2")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("B")
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        }
                        .foregroundStyle(model.isBrushGalleryOpen ? accentFg : .secondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule()
                                .fill(
                                    model.isBrushGalleryOpen
                                        ? Color.accentColor.opacity(colorScheme == .dark ? 0.28 : 0.16)
                                        : (colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055))
                                )
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    model.isBrushGalleryOpen
                                        ? accentFg.opacity(0.55)
                                        : (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.75)),
                                    lineWidth: 0.65
                                )
                        )
                    }
                    .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.94))
                    .help("Explorar los 18 útiles pictóricos en la Galería (B)")
                }

                // Tappable GPU stroke strip (100 % pure Display P3) + full 2-line wrap subtitle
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
                .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.985))
                .help("Abrir Galería de 18 útiles (B)")
            }
            .padding(8.5)
            .liquidGlassCard(cornerRadius: 14, isSelected: model.isBrushGalleryOpen, accent: .accentColor)

            // Customizable 6-Favorite Studio Dock (keys 1..6)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("FAVORITOS")
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        model.toggleBrushGallery()
                    } label: {
                        Text("Ver 18 útiles →")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(LiquidGlassTokens.accentForeground(for: colorScheme))
                    }
                    .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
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
                .padding(.vertical, 5)
                .liquidGlassCard(cornerRadius: 9, isSelected: true, accent: .orange)
                .foregroundStyle(.orange)
            }
        }
    }

    private func favoriteToolChip(_ tool: ToolChoice, shortcutDigit: Int) -> some View {
        let active = model.selectedTool == tool && !model.stylusEraserActive
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)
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
                        .foregroundStyle(active ? accentFg.opacity(0.95) : Color.secondary.opacity(0.65))
                }

                Text(tool.compactChipLabel)
                    .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.74)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .liquidGlassCard(cornerRadius: 10, isSelected: active, accent: .accentColor)
            .foregroundStyle(active ? accentFg : .primary)
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.94))
        .help("\(tool.name) (tecla \(shortcutDigit))")
    }

    // MARK: - 3. Contextual Bespoke Refractive Liquid Glass Atelier Sliders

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
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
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
            .liquidGlassCard(cornerRadius: 8.5, isSelected: active, accent: .accentColor)
            .foregroundStyle(active ? Color.accentColor : .primary)
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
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

    // MARK: - 4. Tactile Vaso (W) & Secar (D) Liquid Glass Illustrated Buttons

    private var tactileWaterAndDrySection: some View {
        let isWetActive = model.telemetry.wetStatus == .wetActive
        let isWetPaused = model.telemetry.wetStatus == .wetPaused
        let isWet = isWetActive || isWetPaused
        let dryAccent: Color = isWetActive ? AtelierPalette.ceruleanWet : (isWetPaused ? AtelierPalette.amberUnsaved : .accentColor)

        return HStack(spacing: 7) {
            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.rinseBrush()
            } label: {
                HStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        Color.white.opacity(0.85),
                                        AtelierPalette.ceruleanLight.opacity(0.75),
                                        AtelierPalette.ceruleanWet.opacity(0.36),
                                    ],
                                    center: UnitPoint(x: 0.32, y: 0.28),
                                    startRadius: 1,
                                    endRadius: 12
                                )
                            )
                            .frame(width: 21, height: 21)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.65), lineWidth: 0.8)
                            )
                        Image(systemName: "drop.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(AtelierPalette.ceruleanWet)
                    }

                    Text("Vaso")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 0)

                    LiquidGlassKeycap(text: "W")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .liquidGlassCard(cornerRadius: 11, isSelected: false, accent: AtelierPalette.ceruleanWet)
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
            .help("Enjuagar el útil en el vaso de agua (W)")

            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.dryInstantly()
            } label: {
                HStack(spacing: 6) {
                    ZStack(alignment: .topTrailing) {
                        ZStack {
                            Circle()
                                .fill(
                                    isWetActive
                                        ? AtelierPalette.ceruleanWet.opacity(0.20)
                                        : (isWetPaused ? AtelierPalette.amberUnsaved.opacity(0.20) : Color.primary.opacity(0.06))
                                )
                                .frame(width: 21, height: 21)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.55), lineWidth: 0.7)
                                )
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

                    LiquidGlassKeycap(text: "D", isActive: isWet, accent: dryAccent)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .liquidGlassCard(cornerRadius: 11, isSelected: isWet, accent: dryAccent)
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
            .help("Secar capa al instante (D / ⌘D)")
        }
    }

    // MARK: - Transient On-Canvas Liquid Glass HUDs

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
                LiquidGlassDivider(.vertical(height: 11))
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
        .padding(.horizontal, 13)
        .padding(.vertical, 6.5)
        .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 14, shadowY: 4)
    }

    private func toastPill(_ toast: StudioToast) -> some View {
        HStack(spacing: 8) {
            if let swatch = toast.swatchColor {
                // Pure Display P3 color swatch
                Circle()
                    .fill(swatch)
                    .frame(width: 14, height: 14)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.55), lineWidth: 0.85)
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
        .padding(.horizontal, 13)
        .padding(.vertical, 7.5)
        .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 14, shadowY: 5)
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
                let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)
                Text("Restaurar recuperación automática")
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Color.accentColor.opacity(colorScheme == .dark ? 0.30 : 0.16), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(accentFg.opacity(0.55), lineWidth: 0.75)
                    )
                    .foregroundStyle(accentFg)
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))

            Button {
                model.discardAutosaveRecovery()
            } label: {
                Text("Descartar")
                    .font(.system(size: 10.5, weight: .medium))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule()
                            .fill(colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055))
                    )
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8.5)
        .liquidGlassCapsule(
            tone: .regular,
            tint: Color.accentColor.opacity(0.08),
            interactive: false,
            shadowRadius: 16,
            shadowY: 6
        )
    }
}
