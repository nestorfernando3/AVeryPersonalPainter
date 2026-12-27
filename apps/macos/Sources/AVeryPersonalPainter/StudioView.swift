import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// 4-Zone AQUA • Atelier Liquid Glass Studio composition:
/// - Translucent behind-window frosted-glass architectural surround (`StudioGlassBackdropView`) framing
///   the 100 % opaque Display P3 Metal cotton paper sheet via exact safe insets
/// - Top: Sculpted two-line crystal `AtelierTopBarView` centered horizontally across the canvas safe area
/// - Left (or Right when left-handed): Plush vertical crystal `AquaToolDockView` (`60 pt`)
/// - Bottom: Sculptural molten organic water-glass `AquaBottomRibbonView` (`60 pt`) with outer micro-droplets
/// - Right (or Left when left-handed): Full-height frosted `AquaRightSidebarView` (`274 pt`) with the sliding
///   `BrushGalleryView` (`B`) and the unfolded half of the single palette, `PhysicalPaletteView` (`P`), inside a coalescing `LiquidGlassContainer`
/// - Focus Mode (`⌃⌘F`) hides all 4 chrome zones and drops safe insets to `.zero`
struct StudioView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var chromeNamespace
    @Namespace private var bannerNamespace
    @Namespace private var paletteNamespace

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

    private var sidebarOnRight: Bool {
        !model.handedness.isRailOnRight
    }

    private var dockPopoverEdge: Edge {
        sidebarOnRight ? .trailing : .leading
    }

    /// A tool is drawing its own handles and actions over the sheet.
    private var isPlacingOverSheet: Bool {
        model.regionSelection.isActive || model.drawingAids.isEditingPerspective
    }

    /// The strip makes room for the actions of the selection and perspective tools.
    private var showsBottomRibbon: Bool {
        model.chrome.showBottomRibbon && !isPlacingOverSheet
    }

    private var computedSafeInsets: ViewportSafeInsetsModel {
        if model.isFocusMode {
            return .zero
        }
        let bottom: Double = showsBottomRibbon || isPlacingOverSheet ? 86 : 20
        if sidebarOnRight {
            return ViewportSafeInsetsModel(top: 76, left: 84, bottom: bottom, right: 286)
        } else {
            return ViewportSafeInsetsModel(top: 76, left: 286, bottom: bottom, right: 84)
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
                StudioGlassBackdropView(theme: model.studioTheme)
                    .ignoresSafeArea()

                CanvasRepresentable(model: model)
                    .ignoresSafeArea()

                // Paused-sheet veil: while an operation holds the engine the canvas neither renders
                // nor accepts strokes, so say so visually instead of looking frozen.
                if model.isPausedSheetVeilVisible {
                    Rectangle()
                        .fill(Color.black.opacity(colorScheme == .dark ? 0.22 : 0.10))
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }

                DrawingAidsOverlay(model: model)
                SelectionOverlay(model: model)

                if !model.isFocusMode {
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

                    if showsBottomRibbon {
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
                    }

                    slimToolDockLayer(dockHeight: dockHeight)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .move(edge: sidebarOnRight ? .leading : .trailing)
                                    .combined(with: .opacity)
                        )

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

                    if model.isBrushDynamicsPopoverOpen {
                        StudioBrushDynamicsLayer(
                            model: model,
                            sidebarOnRight: sidebarOnRight
                        )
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
                    StudioFocusModeExitHint(model: model, sidebarOnRight: sidebarOnRight)
                }

                // Isolated leaf overlays: 120 Hz camera gestures, 30 Hz telemetry, radial drags,
                // option-drag HUD, and file/toast banners NEVER invalidate root `StudioView.body`.
                StudioViewportStatusOverlay(model: model, sidebarOnRight: sidebarOnRight)

                StudioBannerStackOverlay(
                    model: model,
                    safeLeft: safeLeft,
                    safeRight: safeRight,
                    bannerNamespace: bannerNamespace
                )

                StudioOptionDragOverlay(model: model, containerWidth: proxy.size.width)

                StudioTelemetryHUDOverlay(
                    model: model,
                    sidebarOnRight: sidebarOnRight,
                    bottomPadding: 86
                )

                StudioRadialMenuOverlay(
                    model: model,
                    containerSize: CGSize(width: proxy.size.width, height: fullWindowHeight)
                )

                if model.isWelcomeVisible && !model.isFocusMode {
                    WelcomeTipsView(model: model)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
                }

                LiquidGlassWindowBezel()
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : LiquidGlassMotion.morphSpring, value: model.isFocusMode)
            .animation(reduceMotion ? nil : LiquidGlassMotion.morphSpring, value: model.isBrushDynamicsPopoverOpen)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.isPausedSheetVeilVisible)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.isWelcomeVisible)
        }
        .frame(minWidth: 1020, minHeight: 680)
        .preferredColorScheme(model.studioTheme.colorScheme)
        .onExitCommand {
            if model.documentController.cancelActiveFileOperation() {
                return
            }
            _ = model.dismissActiveOverlayOnEscape()
        }
        .onAppear {
            model.updateViewportSafeInsets(computedSafeInsets)
            if let alertState = model.pendingErrorAlert {
                StudioFilePanels.presentErrorAlert(alertState, model: model)
            }
        }
        .onChange(of: computedSafeInsets) { _, nextInsets in
            model.updateViewportSafeInsets(nextInsets)
        }
        .onChange(of: model.pendingErrorAlert) { _, nextAlert in
            if let alertState = nextAlert {
                StudioFilePanels.presentErrorAlert(alertState, model: model)
            }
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
            StudioL10n.string("¿Cambiar el formato del pliego?"),
            isPresented: isCanvasPresetConfirmationPresented,
            presenting: model.pendingCanvasPresetChange
        ) { requested in
            if model.hasUnsavedChanges {
                Button(StudioL10n.string("Guardar y crear pliego nuevo")) {
                    StudioFilePanels.saveAvppDocument(model: model, forceSaveAs: false) { saved in
                        if saved {
                            model.confirmCanvasPresetChange(to: requested)
                        } else {
                            model.cancelPendingCanvasPresetChange()
                        }
                    }
                }
            }

            Button(StudioL10n.string("Crear pliego nuevo"), role: .destructive) {
                model.confirmCanvasPresetChange(to: requested)
            }

            Button(StudioL10n.string("Cancelar"), role: .cancel) {
                model.cancelPendingCanvasPresetChange()
            }
        } message: { requested in
            if model.hasUnsavedChanges {
                Text(
                    StudioL10n.string(
                        "Cambiar el formato a \(requested.label) (\(requested.detailLabel)) crea un pliego nuevo y reemplaza el lienzo actual, sus capas y el historial de deshacer. Tienes cambios sin guardar en «\(model.documentDisplayTitle)»."
                    )
                )
            } else {
                Text(
                    StudioL10n.string(
                        "Cambiar el formato a \(requested.label) (\(requested.detailLabel)) crea un pliego nuevo y reemplaza el lienzo actual, sus capas y el historial de deshacer. Esta acción no se puede deshacer."
                    )
                )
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
        StudioSidebarChromeLayer(
            model: model,
            sidebarOnRight: sidebarOnRight,
            totalHeight: totalHeight,
            secondaryMaxHeight: secondaryMaxHeight,
            chromeNamespace: chromeNamespace,
            paletteNamespace: paletteNamespace
        )
    }
}

// MARK: - Isolated Leaf Chrome & HUD Overlays (Zero Root `StudioView` Invalidation)

private struct StudioSidebarChromeLayer: View {
    let model: StudioModel
    let sidebarOnRight: Bool
    let totalHeight: CGFloat
    let secondaryMaxHeight: CGFloat
    let chromeNamespace: Namespace.ID
    let paletteNamespace: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: sidebarOnRight ? .topTrailing : .topLeading) {
            LiquidGlassContainer(spacing: 14) {
                HStack(alignment: .top, spacing: 0) {
                    if sidebarOnRight {
                        Spacer(minLength: 0)

                        secondaryStudioPanel(maxHeight: secondaryMaxHeight, transitionEdge: .trailing)

                        AquaRightSidebarView(
                            model: model,
                            onRight: true,
                            maxAvailableHeight: totalHeight,
                            paletteNamespace: reduceMotion ? nil : paletteNamespace
                        )
                        .liquidGlassID("aquaSidebar", in: chromeNamespace)
                        .frame(width: AquaKidneyPaletteLayout.sidebarWidth)
                        .frame(maxHeight: .infinity)
                        .ignoresSafeArea(.container, edges: .vertical)
                        .opacity(model.isChromeDimmedForStroke ? 0.26 : 1.0)
                        .zIndex(1)
                    } else {
                        AquaRightSidebarView(
                            model: model,
                            onRight: false,
                            maxAvailableHeight: totalHeight,
                            paletteNamespace: reduceMotion ? nil : paletteNamespace
                        )
                        .liquidGlassID("aquaSidebar", in: chromeNamespace)
                        .frame(width: AquaKidneyPaletteLayout.sidebarWidth)
                        .frame(maxHeight: .infinity)
                        .ignoresSafeArea(.container, edges: .vertical)
                        .opacity(model.isChromeDimmedForStroke ? 0.26 : 1.0)
                        .zIndex(1)

                        secondaryStudioPanel(maxHeight: secondaryMaxHeight, transitionEdge: .leading)

                        Spacer(minLength: 0)
                    }
                }
            }

            // Cantilevered breakout crystal kidney palette floating above the sidebar's inner glass seam
            // so its sculpted upper lobe, waist dewdrops, and live center gradient bloom reach boldly
            // out of the panel into the studio workspace without clipping or hit-test truncation.
            AquaKidneyPaletteView(
                model: model,
                onRight: sidebarOnRight,
                maxAvailableHeight: totalHeight,
                paletteNamespace: reduceMotion ? nil : paletteNamespace
            )
            .opacity(model.isChromeDimmedForStroke ? 0.26 : 1.0)
            .zIndex(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: sidebarOnRight ? .topTrailing : .topLeading)
        .ignoresSafeArea(.container, edges: .top)
        .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isChromeDimmedForStroke)
        .animation(reduceMotion ? nil : LiquidGlassMotion.morphSpring, value: model.isPaletteOpen)
        .animation(reduceMotion ? nil : LiquidGlassMotion.morphSpring, value: model.isBrushGalleryOpen)
    }

    @ViewBuilder
    private func secondaryStudioPanel(maxHeight: CGFloat, transitionEdge: Edge) -> some View {
        if model.isBrushGalleryOpen {
            BrushGalleryView(model: model, maxAvailableHeight: maxHeight)
                .liquidGlassID("studioSecondaryPanel", in: chromeNamespace, transition: .materialize)
                .padding(sidebarOnRight ? .trailing : .leading, 12)
                .padding(.top, 78)
                .padding(.bottom, 86)
                .opacity(model.isChromeDimmedForStroke ? 0.26 : 1.0)
                .transition(reduceMotion ? .opacity : .move(edge: transitionEdge).combined(with: .opacity))
        } else if model.isPaletteOpen {
            PhysicalPaletteView(
                model: model,
                maxAvailableHeight: maxHeight,
                sidebarOnRight: sidebarOnRight,
                paletteNamespace: reduceMotion ? nil : paletteNamespace
            )
                .liquidGlassID("studioSecondaryPanel", in: chromeNamespace, transition: .materialize)
                .padding(.top, 78)
                .padding(.bottom, 86)
                .opacity(model.isChromeDimmedForStroke ? 0.26 : 1.0)
                // Opacity only: the pans already travel from their kidney wells.
                .transition(.opacity)
        }
    }
}

private struct StudioBrushDynamicsLayer: View {
    let model: StudioModel
    let sidebarOnRight: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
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
                                .font(LiquidGlassTokens.Typography.tinySemibold)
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
                                .atelierHitTarget()
                        }
                        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
                        .padding(.top, 10.5)
                        .padding(.trailing, 43)
                        .help(StudioL10n.string("Cerrar dinámica del útil (Esc)"))
                        .accessibilityLabel(StudioL10n.string("Cerrar dinámica del útil"))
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
        .opacity(model.isChromeDimmedForStroke ? 0.22 : 1.0)
        .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isChromeDimmedForStroke)
        .onExitCommand {
            model.closeBrushDynamicsPopover()
        }
    }
}

private struct StudioFocusModeExitHint: View {
    let model: StudioModel
    let sidebarOnRight: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let focusKeys = ShortcutsCatalog.entry(for: .toggleFocusMode).displayKeys
        VStack {
            HStack {
                if sidebarOnRight { Spacer() }
                Button {
                    model.toggleFocusMode()
                } label: {
                    Label(
                        StudioL10n.string("\(focusKeys) · Estudio"),
                        systemImage: sidebarOnRight ? "sidebar.right" : "sidebar.left"
                    )
                    .font(LiquidGlassTokens.Typography.compactMedium)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                }
                .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
                .liquidGlassCapsule(tone: .regular, interactive: true, shadowRadius: 12, shadowY: 4)
                .accessibilityLabel(StudioL10n.string("Salir del modo enfoque (\(focusKeys))"))
                .padding(sidebarOnRight ? .trailing : .leading, 14)
                .padding(.top, sidebarOnRight ? 14 : 44)
                if !sidebarOnRight { Spacer() }
            }
            Spacer()
        }
        .ignoresSafeArea(.container, edges: .top)
        .opacity(model.isChromeDimmedForStroke ? 0.14 : 0.84)
        .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isChromeDimmedForStroke)
    }
}

private struct StudioViewportStatusOverlay: View {
    let model: StudioModel
    let sidebarOnRight: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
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
            .opacity(model.isChromeDimmedForStroke ? 0.28 : 1.0)
            .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isChromeDimmedForStroke)
        }
    }
}

private struct StudioOptionDragOverlay: View {
    let model: StudioModel
    let containerWidth: CGFloat

    var body: some View {
        if let hud = model.optionDragHUD {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Text(StudioL10n.string("Tamaño"))
                        .foregroundStyle(.secondary)
                    Text(verbatim: "\(Int(hud.sizePx.rounded())) px")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
                if hud.showWater {
                    LiquidGlassDivider(.vertical(height: 11))
                    HStack(spacing: 4) {
                        Text(StudioL10n.string("Agua"))
                            .foregroundStyle(.secondary)
                        Text(verbatim: "\(Int((hud.water * 100.0).rounded()))%")
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                }
            }
            .font(LiquidGlassTokens.Typography.roundedHUD)
            .padding(.horizontal, 13)
            .padding(.vertical, 6.5)
            .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 14, shadowY: 4)
            .position(
                x: min(max(hud.locationYDown.x, 110), max(containerWidth - 110, 110)),
                y: max(hud.locationYDown.y - 46, 44)
            )
            .allowsHitTesting(false)
        }
    }
}

private struct StudioTelemetryHUDOverlay: View {
    let model: StudioModel
    let sidebarOnRight: Bool
    let bottomPadding: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !model.isFocusMode && model.showTelemetryHUD {
            VStack {
                Spacer()
                HStack {
                    if !sidebarOnRight { Spacer() }
                    TelemetryHUDView(model: model)
                        .padding(sidebarOnRight ? .leading : .trailing, 86)
                        .padding(.bottom, bottomPadding)
                    if sidebarOnRight { Spacer() }
                }
            }
            .opacity(model.isChromeDimmedForStroke ? 0.26 : 0.96)
            .allowsHitTesting(false)
            .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isChromeDimmedForStroke)
        }
    }
}

private struct StudioRadialMenuOverlay: View {
    let model: StudioModel
    let containerSize: CGSize

    var body: some View {
        if model.radialMenu.isOpen {
            RadialMenuView(
                model: model,
                center: model.radialMenu.centerYDown,
                containerSize: containerSize
            )
            .ignoresSafeArea()
        }
    }
}

private struct StudioBannerStackOverlay: View {
    let model: StudioModel
    let safeLeft: CGFloat
    let safeRight: CGFloat
    let bannerNamespace: Namespace.ID
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if model.activeFileOperation != nil || model.isRecoveryBannerVisible || model.toast != nil {
            let secondaryPanelOpen = !model.isFocusMode && (model.isPaletteOpen || model.isBrushGalleryOpen)
            LiquidGlassContainer(spacing: 8) {
                VStack(spacing: 8) {
                    if secondaryPanelOpen { Spacer() }

                    if let fileOp = model.activeFileOperation {
                        fileOperationBanner(fileOp)
                            .liquidGlassID("fileOperationBanner", in: bannerNamespace, transition: .materialize)
                            .allowsHitTesting(fileOp.isCancellable)
                            .transition(reduceMotion ? .opacity : .move(edge: secondaryPanelOpen ? .bottom : .top).combined(with: .opacity))
                    }

                    if model.isRecoveryBannerVisible {
                        recoveryBanner
                            .liquidGlassID("recoveryBanner", in: bannerNamespace, transition: .materialize)
                            .opacity(model.isChromeDimmedForStroke ? 0.28 : 1.0)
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
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.activeFileOperation)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.isRecoveryBannerVisible)
            .animation(reduceMotion ? nil : LiquidGlassMotion.morphSpring, value: secondaryPanelOpen)
            .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isChromeDimmedForStroke)
        }
    }

    private func fileOperationBanner(_ operation: FileOperationProgress) -> some View {
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        let clampedFraction = operation.fractionCompleted.map { min(max($0, 0.0), 1.0) }
        let percentText = clampedFraction.map { "\(Int(($0 * 100.0).rounded()))%" }

        return HStack(spacing: 10) {
            HStack(spacing: 8.5) {
                if reduceMotion || clampedFraction != nil {
                    Image(systemName: operation.kind.symbolName)
                        .font(LiquidGlassTokens.Typography.iconCompact)
                        .foregroundStyle(accent)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                        .frame(width: 14, height: 14)
                }

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        Text(operation.localizedMessage)
                            .font(LiquidGlassTokens.Typography.labelSemibold)
                            .foregroundStyle(.primary)
                        if let percentText {
                            Text(verbatim: percentText)
                                .font(LiquidGlassTokens.Typography.monoCaptionSemibold)
                                .monospacedDigit()
                                .foregroundStyle(accent)
                        }
                    }

                    if let fraction = clampedFraction {
                        ProgressView(value: fraction, total: 1.0)
                            .progressViewStyle(.linear)
                            .tint(accent)
                            .frame(width: 148)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: fraction)
                    }

                    let subtitleParts = [operation.documentName, operation.statusDetail ?? ""]
                        .filter { !$0.isEmpty }
                    if !subtitleParts.isEmpty {
                        Text(subtitleParts.joined(separator: " · "))
                            .font(LiquidGlassTokens.Typography.micro)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(operation.localizedMessage) \(operation.documentName)")
            .accessibilityValue(
                [percentText, operation.statusDetail]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: ", ")
            )

            if operation.isCancellable {
                Button {
                    _ = model.documentController.cancelActiveFileOperation()
                } label: {
                    Text(StudioL10n.string("Cancelar"))
                        .font(LiquidGlassTokens.Typography.compactMedium)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(
                            Capsule()
                                .fill(LiquidGlassTokens.Palette.neutralBadgeFill(for: colorScheme))
                        )
                        .foregroundStyle(operation.isCancelling ? .tertiary : .primary)
                }
                .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
                .disabled(operation.isCancelling)
                .accessibilityLabel(StudioL10n.string("Cancelar exportación de time-lapse"))
                .accessibilityHint(StudioL10n.string("Detiene la exportación sin modificar la obra ni archivos previos"))
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 7.5)
        .liquidGlassCapsule(
            tone: .regular,
            tint: accent.opacity(colorScheme == .dark ? 0.12 : 0.08),
            interactive: operation.isCancellable,
            shadowRadius: 14,
            shadowY: 5
        )
    }

    private func toastPill(_ toast: StudioToast) -> some View {
        HStack(spacing: 8) {
            if let swatch = toast.swatchColor {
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
                    .font(LiquidGlassTokens.Typography.labelSemibold)
                    .foregroundStyle(.primary)
                if let detail = toast.detail, !detail.isEmpty {
                    Text(detail)
                        .font(LiquidGlassTokens.Typography.micro)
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
                .font(LiquidGlassTokens.Typography.iconStandard)
                .foregroundStyle(LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast))

            VStack(alignment: .leading, spacing: 1) {
                Text(StudioL10n.string("Se encontró una recuperación automática"))
                    .font(LiquidGlassTokens.Typography.labelSemibold)
                    .foregroundStyle(.primary)
                if let date = model.recoveryTimestamp {
                    let formattedDate = date.formatted(date: .abbreviated, time: .shortened)
                    Text(StudioL10n.string("Guardado automático del \(formattedDate)"))
                        .font(LiquidGlassTokens.Typography.micro)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                Task { @MainActor in
                    _ = await model.restoreAutosaveRecoveryAsync()
                }
            } label: {
                let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
                Text(StudioL10n.string("Restaurar recuperación automática"))
                    .font(LiquidGlassTokens.Typography.compactSemibold)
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
                Text(StudioL10n.string("Descartar"))
                    .font(LiquidGlassTokens.Typography.compactMedium)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule()
                            .fill(LiquidGlassTokens.Palette.neutralBadgeFill(for: colorScheme))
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
