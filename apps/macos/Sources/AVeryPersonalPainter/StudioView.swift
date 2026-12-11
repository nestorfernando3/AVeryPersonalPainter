import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// 4-Zone AQUA • Atelier Liquid Glass Studio composition:
/// - Translucent behind-window frosted-glass architectural surround (`StudioGlassBackdropView`) framing
///   the 100 % opaque Display P3 Metal cotton paper sheet via exact safe insets
/// - Top: Sculpted two-line crystal `AtelierTopBarView` centered horizontally across the canvas safe area
/// - Left (or Right when left-handed): Plush vertical crystal `AquaToolDockView` (`60 pt`)
/// - Bottom: Sculptural molten organic water-glass `AquaBottomRibbonView` (`60 pt`) with outer micro-droplets
/// - Right (or Left when left-handed): Full-height frosted `AquaRightSidebarView` (`274 pt`) with sliding
///   `BrushGalleryView` (`B`) and `PhysicalPaletteView` (`P`) inside a coalescing `LiquidGlassContainer`
/// - Focus Mode (`⌃⌘F`) hides all 4 chrome zones and drops safe insets to `.zero`
struct StudioView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var chromeNamespace
    @Namespace private var bannerNamespace

    private var isCanvasPresetConfirmationPresented: Binding<Bool> {
        Binding(
            get: { model.pendingCanvasPresetChange != nil },
            set: { presented in
                if !presented {
                    model.cancelPendingCanvasPresetChange()
                }
            }
        )
    }

    /// Default `.rightHanded` (`handedness.isRailOnRight == false`) pins the full-height AQUA studio
    /// sidebar on the RIGHT and floats the slender crystal tool dock on the LEFT.
    /// `.leftHanded` (`handedness.isRailOnRight == true`) cleanly mirrors both zones.
    private var sidebarOnRight: Bool {
        !model.handedness.isRailOnRight
    }

    private var dockPopoverEdge: Edge {
        sidebarOnRight ? .trailing : .leading
    }

    private var computedSafeInsets: ViewportSafeInsetsModel {
        if model.isFocusMode {
            return .zero
        }
        if sidebarOnRight {
            return ViewportSafeInsetsModel(top: 76, left: 84, bottom: 86, right: 286)
        } else {
            return ViewportSafeInsetsModel(top: 76, left: 286, bottom: 86, right: 84)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let safeLeft = CGFloat(computedSafeInsets.left)
            let safeRight = CGFloat(computedSafeInsets.right)
            let fullWindowHeight = proxy.size.height + proxy.safeAreaInsets.top
            let secondaryMaxHeight = max(fullWindowHeight - 164, 320)
            let dockHeight = min(max(fullWindowHeight - 78, 512), 822)

            ZStack {
                // Live behind-window translucent macOS frosted-glass architectural surround
                StudioGlassBackdropView(theme: model.studioTheme)
                    .ignoresSafeArea()

                // Full-bleed Metal watercolor & dry-media surface (100 % opaque Display P3 cotton paper over transparent surround)
                CanvasRepresentable(model: model)
                    .ignoresSafeArea()

                // 4-Zone AQUA • Atelier Chrome
                if !model.isFocusMode {
                    // Zone 1 (Top): Sculpted Two-Line Crystal Capsule centered over canvas safe area
                    // Ignores top titlebar safe area so it sits cleanly level with macOS traffic lights (y = 10..64pt)
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            Spacer(minLength: 0)
                            AtelierTopBarView(model: model)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, safeLeft)
                        .padding(.trailing, safeRight)
                        .padding(.top, 10)
                        Spacer(minLength: 0)
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))

                    // Zone 2 (Bottom): Organic Horizontal Liquid Glass Ribbon centered beneath canvas safe area
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        HStack(spacing: 0) {
                            Spacer(minLength: 0)
                            AquaBottomRibbonView(model: model)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, safeLeft)
                        .padding(.trailing, safeRight)
                        .padding(.bottom, 14)
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))

                    // Zone 3 (Slim Tool Dock): Slender Vertical Crystal Glass Capsule
                    slimToolDockLayer(dockHeight: dockHeight)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .move(edge: sidebarOnRight ? .leading : .trailing)
                                    .combined(with: .opacity)
                        )

                    // Zone 4 (Full-Height Studio Sidebar + Sliding Brush Gallery / Physical Palette)
                    sidebarChromeLayer(
                        totalHeight: fullWindowHeight,
                        secondaryMaxHeight: secondaryMaxHeight
                    )
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: sidebarOnRight ? .trailing : .leading)
                                .combined(with: .opacity)
                    )

                    // Floating Brush Dynamics Liquid Glass Panel anchored beside Dock Slot 10
                    // (guarantees 0.0pt bottom overhang at every window size & exact Slot 10 proximity)
                    if model.isBrushDynamicsPopoverOpen {
                        dockBrushDynamicsPanelLayer
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .scale(
                                        scale: 0.94,
                                        anchor: sidebarOnRight ? .bottomLeading : .bottomTrailing
                                    )
                                    .combined(with: .opacity)
                            )
                    }
                } else {
                    focusModeExitHint
                }

                // Canvas-corner camera transform badge (when zoomed/mirrored, or any non-default transform in Focus mode).
                // When only rotated in Normal mode (`100%`, not mirrored), the Top Capsule's coalescing `15° ↺`
                // crystal droplet pill acts as the single calm rotation indicator with zero duplicate pills.
                // Always clears Top Capsule (`y = 10..64pt`), Left/Right Dock (`74pt`), Sidebar (`274pt`),
                // and macOS top-left traffic lights (`y = 12..28pt`) in both Right- and Left-Handed modes.
                if !model.camera.isDefault && (model.isFocusMode || abs(model.camera.zoom - 1.0) >= 0.015 || model.camera.flipX) {
                    VStack {
                        HStack {
                            if !sidebarOnRight { Spacer() }
                            ViewportStatusPill(model: model)
                                .padding(.top, model.isFocusMode ? (sidebarOnRight ? 44 : 14) : 78)
                                .padding(sidebarOnRight ? .leading : .trailing, model.isFocusMode ? 14 : 86)
                            if sidebarOnRight { Spacer() }
                        }
                        Spacer()
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .opacity(model.isActivelyPainting ? 0.28 : 1.0)
                    .allowsHitTesting(!model.isActivelyPainting)
                    .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
                }

                // Recovery banner & quiet studio toast (centered cleanly in canvas safe area; glides above bottom ribbon when Palette/Gallery is open)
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
                                    .transition(reduceMotion ? .opacity : .move(edge: secondaryPanelOpen ? .bottom : .top).combined(with: .opacity))
                            }

                            if let toast = model.toast {
                                toastPill(toast)
                                    .liquidGlassID("studioToast", in: bannerNamespace, transition: .materialize)
                                    .allowsHitTesting(false)
                                    .transition(reduceMotion ? .opacity : .move(edge: secondaryPanelOpen ? .bottom : .top).combined(with: .opacity))
                            }

                            if !secondaryPanelOpen { Spacer() }
                        }
                    }
                    .padding(.leading, safeLeft)
                    .padding(.trailing, safeRight)
                    .padding(.top, secondaryPanelOpen ? 0 : (model.isFocusMode ? 14 : 78))
                    .padding(.bottom, secondaryPanelOpen ? 86 : 0)
                    .ignoresSafeArea(.container, edges: .top)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.isRecoveryBannerVisible)
                    .animation(reduceMotion ? nil : LiquidGlassMotion.morphSpring, value: secondaryPanelOpen)
                    .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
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

                // Opt-in Technical Telemetry HUD (strictly hidden by default so frosted studio glass remains serene)
                if !model.isFocusMode && model.showTelemetryHUD {
                    bottomDockSideCorner(bottomPadding: proxy.size.width < 1360 ? 86 : 18) {
                        TelemetryHUDView(model: model)
                    }
                    .opacity(model.isActivelyPainting ? 0.26 : 0.96)
                    .allowsHitTesting(false)
                    .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
                }

                // Sculpted AQUA • Atelier Crystal Compass Radial Quick Menu (stylus barrel / secondary button)
                // Shares exact full-window `.ignoresSafeArea()` coordinates with `CanvasNSView`.
                if model.radialMenu.isOpen {
                    RadialMenuView(
                        model: model,
                        center: model.radialMenu.centerYDown,
                        containerSize: CGSize(width: proxy.size.width, height: fullWindowHeight)
                    )
                    .ignoresSafeArea()
                }

                // Outermost sunlit Fresnel crystal perimeter bezel around the studio window
                LiquidGlassWindowBezel()
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : LiquidGlassMotion.morphSpring, value: model.isFocusMode)
            .animation(reduceMotion ? nil : LiquidGlassMotion.morphSpring, value: model.isBrushDynamicsPopoverOpen)
        }
        .frame(minWidth: 1020, minHeight: 680)
        .preferredColorScheme(model.studioTheme.colorScheme)
        .onExitCommand {
            _ = model.dismissActiveOverlayOnEscape()
        }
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
        .alert(
            "¿Cambiar el formato del pliego?",
            isPresented: isCanvasPresetConfirmationPresented,
            presenting: model.pendingCanvasPresetChange
        ) { requested in
            if model.hasUnsavedChanges {
                Button("Guardar y crear pliego nuevo") {
                    let saved = StudioFilePanels.saveAvppDocument(model: model, forceSaveAs: false)
                    if saved {
                        model.confirmCanvasPresetChange(to: requested)
                    } else {
                        model.cancelPendingCanvasPresetChange()
                    }
                }
            }

            Button("Crear pliego nuevo", role: .destructive) {
                model.confirmCanvasPresetChange(to: requested)
            }

            Button("Cancelar", role: .cancel) {
                model.cancelPendingCanvasPresetChange()
            }
        } message: { requested in
            if model.hasUnsavedChanges {
                Text("Cambiar el formato a \(requested.label) (\(requested.detailLabel)) crea un pliego nuevo y reemplaza el lienzo actual, sus capas y el historial de deshacer. Tienes cambios sin guardar en «\(model.documentDisplayTitle)».")
            } else {
                Text("Cambiar el formato a \(requested.label) (\(requested.detailLabel)) crea un pliego nuevo y reemplaza el lienzo actual, sus capas y el historial de deshacer. Esta acción no se puede deshacer.")
            }
        }
    }

    // MARK: - Zone 3: Slim Vertical Aqua Tool Dock

    private func slimToolDockLayer(dockHeight: CGFloat) -> some View {
        HStack(spacing: 0) {
            if !sidebarOnRight {
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                AquaToolDockView(model: model, popoverEdge: dockPopoverEdge)
                    .frame(height: dockHeight)
                Spacer(minLength: 0)
            }
            .padding(.top, 30)
            .padding(.bottom, 14)
            .padding(sidebarOnRight ? .leading : .trailing, 14)

            if sidebarOnRight {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Zone 4: Full-Height Aqua Sidebar + Sliding Brush Gallery / Physical Palette

    private func sidebarChromeLayer(totalHeight: CGFloat, secondaryMaxHeight: CGFloat) -> some View {
        LiquidGlassContainer(spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                if sidebarOnRight {
                    Spacer(minLength: 0)

                    secondaryStudioPanel(maxHeight: secondaryMaxHeight, transitionEdge: .trailing)

                    AquaRightSidebarView(
                        model: model,
                        onRight: true,
                        maxAvailableHeight: totalHeight
                    )
                    .liquidGlassID("aquaSidebar", in: chromeNamespace)
                    .frame(width: 274)
                    .frame(maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: .vertical)
                    .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                    .allowsHitTesting(!model.isActivelyPainting)
                } else {
                    AquaRightSidebarView(
                        model: model,
                        onRight: false,
                        maxAvailableHeight: totalHeight
                    )
                    .liquidGlassID("aquaSidebar", in: chromeNamespace)
                    .frame(width: 274)
                    .frame(maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: .vertical)
                    .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                    .allowsHitTesting(!model.isActivelyPainting)

                    secondaryStudioPanel(maxHeight: secondaryMaxHeight, transitionEdge: .leading)

                    Spacer(minLength: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: sidebarOnRight ? .topTrailing : .topLeading)
        .ignoresSafeArea(.container, edges: .top)
        .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
        .animation(reduceMotion ? nil : LiquidGlassMotion.morphSpring, value: model.isPaletteOpen)
        .animation(reduceMotion ? nil : LiquidGlassMotion.morphSpring, value: model.isBrushGalleryOpen)
    }

    @ViewBuilder
    private func secondaryStudioPanel(maxHeight: CGFloat, transitionEdge: Edge) -> some View {
        if model.isBrushGalleryOpen {
            BrushGalleryView(model: model, maxAvailableHeight: maxHeight)
                .liquidGlassID("studioSecondaryPanel", in: chromeNamespace, transition: .materialize)
                .padding(.top, 78)
                .padding(.bottom, 86)
                .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                .allowsHitTesting(!model.isActivelyPainting)
                .transition(reduceMotion ? .opacity : .move(edge: transitionEdge).combined(with: .opacity))
        } else if model.isPaletteOpen {
            PhysicalPaletteView(model: model, maxAvailableHeight: maxHeight)
                .liquidGlassID("studioSecondaryPanel", in: chromeNamespace, transition: .materialize)
                .padding(.top, 78)
                .padding(.bottom, 86)
                .opacity(model.isActivelyPainting ? 0.26 : 1.0)
                .allowsHitTesting(!model.isActivelyPainting)
                .transition(reduceMotion ? .opacity : .move(edge: transitionEdge).combined(with: .opacity))
        }
    }

    // MARK: - Floating Brush Dynamics Liquid Glass Panel (Anchored Beside Dock Slot 10)

    private var dockBrushDynamicsPanelLayer: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            HStack(alignment: .bottom, spacing: 0) {
                if !sidebarOnRight {
                    Spacer(minLength: 0)
                }

                BrushDynamicsPopoverView(model: model)
                    .overlay(alignment: .topTrailing) {
                        Button {
                            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                            model.closeBrushDynamicsPopover()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(colorScheme == .dark ? Color.primary.opacity(0.82) : Color.secondary)
                                .frame(width: 22, height: 22)
                                .background(
                                    Circle()
                                        .fill(LiquidGlassTokens.innerCardFill(for: colorScheme))
                                )
                                .overlay(
                                    Circle()
                                        .strokeBorder(LiquidGlassTokens.bezelRim(for: colorScheme), lineWidth: 0.7)
                                )
                        }
                        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
                        .padding(.top, 10.5)
                        .padding(.trailing, 43)
                        .help("Cerrar dinámica del útil (Esc)")
                        .accessibilityLabel("Cerrar dinámica del útil")
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .liquidGlassPanel(
                        cornerRadius: 20,
                        tone: .regular,
                        interactive: false,
                        shadowRadius: 24,
                        shadowY: 10
                    )

                if sidebarOnRight {
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.top, 78)
        .padding(.bottom, 16)
        .padding(sidebarOnRight ? .leading : .trailing, 84)
        .ignoresSafeArea(.container, edges: .top)
        .opacity(model.isActivelyPainting ? 0.22 : 1.0)
        .allowsHitTesting(!model.isActivelyPainting)
        .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
        .onExitCommand {
            model.closeBrushDynamicsPopover()
        }
    }

    // MARK: - Bottom Corner Helper & Focus Mode Exit Pill

    private func bottomDockSideCorner<Content: View>(
        bottomPadding: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack {
            Spacer()
            HStack {
                if !sidebarOnRight { Spacer() }
                content()
                    .padding(sidebarOnRight ? .leading : .trailing, 86)
                    .padding(.bottom, bottomPadding)
                if sidebarOnRight { Spacer() }
            }
        }
    }

    private var focusModeExitHint: some View {
        let focusKeys = ShortcutsCatalog.entry(for: .toggleFocusMode).displayKeys
        return VStack {
            HStack {
                if sidebarOnRight { Spacer() }
                Button {
                    model.toggleFocusMode()
                } label: {
                    Label("\(focusKeys) · Estudio", systemImage: sidebarOnRight ? "sidebar.right" : "sidebar.left")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                }
                .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
                .liquidGlassCapsule(tone: .regular, interactive: true, shadowRadius: 12, shadowY: 4)
                .accessibilityLabel("Salir del modo enfoque (\(focusKeys))")
                .padding(sidebarOnRight ? .trailing : .leading, 14)
                .padding(.top, sidebarOnRight ? 14 : 44)
                if !sidebarOnRight { Spacer() }
            }
            Spacer()
        }
        .ignoresSafeArea(.container, edges: .top)
        .opacity(model.isActivelyPainting ? 0.14 : 0.84)
        .allowsHitTesting(!model.isActivelyPainting)
        .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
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
                .foregroundStyle(LiquidGlassTokens.accentForeground(for: colorScheme))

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
                    .background(accentFg.opacity(colorScheme == .dark ? 0.24 : 0.14), in: Capsule())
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
            tint: LiquidGlassTokens.aquaCeruleanLight.opacity(colorScheme == .dark ? 0.10 : 0.08),
            interactive: false,
            shadowRadius: 16,
            shadowY: 6
        )
    }
}
