import AVeryPersonalPainterCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Non-Activating Floating NSPanel Controller for Reference Image

/// Dedicated controller owning a true floating, non-activating `NSPanel` for the Reference Image.
/// Opening, dragging, or sampling the reference image NEVER steals keyboard focus from the main
/// painting canvas (`orderFront(nil)`, `.nonactivatingPanel`, `becomesKeyOnlyIfNeeded = true`).
@MainActor
final class ReferencePanelController: NSObject, NSWindowDelegate {
    private let model: StudioModel
    private var panel: NSPanel?

    init(model: StudioModel) {
        self.model = model
        super.init()
    }

    var window: NSPanel? { panel }

    func showOrFront(relativeTo mainWindow: NSWindow? = nil) {
        let targetPanel = ensurePanel(relativeTo: mainWindow)
        syncAppearanceAndLevel(on: targetPanel)
        if model.referenceImage == nil {
            model.restoreSavedReferenceImageAsync()
        }
        // CRITICAL: `orderFront(nil)` — never `makeKeyAndOrderFront` — so keyboard shortcuts
        // and stylus focus stay anchored on the main studio canvas.
        targetPanel.orderFront(nil)
        model.isReferenceWindowOpen = true
    }

    func close() {
        panel?.close()
        model.isReferenceWindowOpen = false
        model.evictReferenceCachesOnPanelClose()
    }

    func updateTheme(_ theme: StudioThemeChoice) {
        guard let panel else { return }
        let targetAppearanceName: NSAppearance.Name = theme == .lightStone ? .aqua : .darkAqua
        if panel.appearance?.name != targetAppearanceName {
            panel.appearance = NSAppearance(named: targetAppearanceName)
        }
        if panel.isOpaque {
            panel.isOpaque = false
        }
        if panel.backgroundColor != .clear {
            panel.backgroundColor = .clear
        }
        if !panel.titlebarAppearsTransparent {
            panel.titlebarAppearsTransparent = true
        }
        if panel.titlebarSeparatorStyle != .none {
            panel.titlebarSeparatorStyle = .none
        }
        if !panel.hasShadow {
            panel.hasShadow = true
        }
    }

    func updateLevel(alwaysOnTop: Bool) {
        panel?.level = alwaysOnTop ? .floating : .normal
    }

    func windowWillClose(_ notification: Notification) {
        model.isReferenceWindowOpen = false
        model.evictReferenceCachesOnPanelClose()
    }

    private func ensurePanel(relativeTo mainWindow: NSWindow?) -> NSPanel {
        if let existing = panel {
            return existing
        }

        let styleMask: NSWindow.StyleMask = [
            .titled,
            .closable,
            .resizable,
            .utilityWindow,
            .nonactivatingPanel,
            .fullSizeContentView,
        ]
        let created = NSPanel(
            contentRect: initialPanelFrame(relativeTo: mainWindow),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        created.title = StudioL10n.string("Imagen de referencia")
        created.identifier = NSUserInterfaceItemIdentifier("reference-panel")
        created.isOpaque = false
        created.backgroundColor = .clear
        created.titlebarAppearsTransparent = true
        created.titlebarSeparatorStyle = .none
        created.hasShadow = true
        created.isFloatingPanel = true
        created.hidesOnDeactivate = false
        created.becomesKeyOnlyIfNeeded = true
        created.tabbingMode = .disallowed
        created.isReleasedWhenClosed = false
        created.minSize = NSSize(width: 324, height: 400)
        created.alphaValue = 1.0
        created.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        created.delegate = self

        let hosting = NSHostingController(rootView: ReferenceImageWindowView(model: model))
        created.contentViewController = hosting
        syncAppearanceAndLevel(on: created)
        panel = created
        return created
    }

    private func syncAppearanceAndLevel(on targetPanel: NSPanel) {
        targetPanel.level = model.referenceAlwaysOnTop ? .floating : .normal
        targetPanel.alphaValue = 1.0
        if targetPanel.isOpaque {
            targetPanel.isOpaque = false
        }
        if targetPanel.backgroundColor != .clear {
            targetPanel.backgroundColor = .clear
        }
        if !targetPanel.titlebarAppearsTransparent {
            targetPanel.titlebarAppearsTransparent = true
        }
        if targetPanel.titlebarSeparatorStyle != .none {
            targetPanel.titlebarSeparatorStyle = .none
        }
        if !targetPanel.hasShadow {
            targetPanel.hasShadow = true
        }
        let targetAppearanceName: NSAppearance.Name = model.studioTheme == .lightStone ? .aqua : .darkAqua
        if targetPanel.appearance?.name != targetAppearanceName {
            targetPanel.appearance = NSAppearance(named: targetAppearanceName)
        }
    }

    private func initialPanelFrame(relativeTo mainWindow: NSWindow?) -> NSRect {
        let width: CGFloat = 372
        let height: CGFloat = 486
        // Right-handed default (`!handedness.isRailOnRight`) places the 274 pt AQUA sidebar on
        // the right; left-handed mirrors it to the left. Reserve 292 pt (274 pt + 18 pt breathing
        // gap) so the floating Reference Panel never covers the kidney palette or sliders.
        let sidebarOnRight = !model.handedness.isRailOnRight
        let sidebarClearance: CGFloat = 292
        let screenMargin: CGFloat = 12
        let visible = mainWindow?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame

        var x: CGFloat
        var y: CGFloat
        if let mainFrame = mainWindow?.frame {
            x = sidebarOnRight
                ? mainFrame.maxX - width - sidebarClearance
                : mainFrame.minX + sidebarClearance
            y = mainFrame.maxY - height - 108
        } else if let visible {
            x = sidebarOnRight
                ? visible.maxX - width - sidebarClearance
                : visible.minX + sidebarClearance
            y = visible.maxY - height - 108
        } else {
            return NSRect(x: 780, y: 260, width: width, height: height)
        }

        if let visible {
            let minX = visible.minX + screenMargin
            let maxX = max(minX, visible.maxX - width - screenMargin)
            x = min(max(x, minX), maxX)

            let minY = visible.minY + screenMargin
            let maxY = max(minY, visible.maxY - height - screenMargin)
            y = min(max(y, minY), maxY)
        }

        return NSRect(x: x, y: y, width: width, height: height)
    }
}

/// Keeps the hosting `NSPanel` floating level, translucent Liquid Glass window attributes,
/// and `alphaValue = 1.0` synced so panel titlebar and controls remain crisp regardless of image opacity.
private struct ReferencePanelConfigurator: NSViewRepresentable {
    let alwaysOnTop: Bool
    let theme: StudioThemeChoice

    final class ConfigNSView: NSView {
        var alwaysOnTop: Bool = true
        var theme: StudioThemeChoice = .lightStone

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyConfiguration()
        }

        func applyConfiguration() {
            guard let window else { return }
            window.tabbingMode = .disallowed
            window.level = alwaysOnTop ? .floating : .normal
            window.alphaValue = 1.0
            if window.isOpaque {
                window.isOpaque = false
            }
            if window.backgroundColor != .clear {
                window.backgroundColor = .clear
            }
            if !window.titlebarAppearsTransparent {
                window.titlebarAppearsTransparent = true
            }
            if window.titlebarSeparatorStyle != .none {
                window.titlebarSeparatorStyle = .none
            }
            if !window.hasShadow {
                window.hasShadow = true
            }
            let targetAppearanceName: NSAppearance.Name = theme == .lightStone ? .aqua : .darkAqua
            if window.appearance?.name != targetAppearanceName {
                window.appearance = NSAppearance(named: targetAppearanceName)
            }
            window.collectionBehavior.insert(.moveToActiveSpace)
        }
    }

    func makeNSView(context: Context) -> ConfigNSView {
        let view = ConfigNSView(frame: .zero)
        view.alwaysOnTop = alwaysOnTop
        view.theme = theme
        return view
    }

    func updateNSView(_ nsView: ConfigNSView, context: Context) {
        nsView.alwaysOnTop = alwaysOnTop
        nsView.theme = theme
        nsView.applyConfiguration()
    }
}

// MARK: - Liquid Glass Reference Image Window View

/// Floating Reference Image panel (`Visualización → Imagen de referencia…`, `⇧⌘R`):
/// wraps an **unmodified, color-faithful Display P3** reference image viewport between floating
/// Liquid Glass chrome panels — supporting PNG/JPEG/HEIC/WebP/TIFF loading & Finder drag-drop,
/// image-only Opacity (`25%..100%`), cached Value Study modes (`Color`, `Grises`, `3 tonos`,
/// `5 tonos`), Horizontal Flip, smooth Pinch Zoom (`100%..400%`) + clamped Pan + Double-Click,
/// and the cached 5×5 Linear Beer-Lambert Physical Eyedropper with honest Split Swatch + `ΔE`.
struct ReferenceImageWindowView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let supportedImageTypes: [UTType] = [
        .png,
        .jpeg,
        .heic,
        .webP,
        .tiff,
    ]

    private var neutralGalleryBacking: Color {
        LiquidGlassTokens.color(.surfaceSunken, for: colorScheme)
    }

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
    }

    private var isZoomOrPanModified: Bool {
        abs(model.referenceZoom - 1.0) > 0.01
            || abs(model.referencePanOffset.width) > 0.5
            || abs(model.referencePanOffset.height) > 0.5
    }

    var body: some View {
        ZStack {
            StudioGlassBackdropView(theme: model.studioTheme, intensity: .utilityPanel)
                .ignoresSafeArea()

            VStack(spacing: 8) {
                topToolbar
                    .padding(.horizontal, 8)
                    .padding(.top, 4)

                // Pure, color-faithful reference image viewport (ZERO glass blur/refraction over photo)
                imageViewport
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 8)

                bottomControls
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
            }

            LiquidGlassWindowBezel(cornerRadiusOverride: 14)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .frame(minWidth: 324, minHeight: 400)
        .preferredColorScheme(model.studioTheme.colorScheme)
        .background(
            ReferencePanelConfigurator(
                alwaysOnTop: model.referenceAlwaysOnTop,
                theme: model.studioTheme
            )
            .frame(width: 0, height: 0)
        )
        .onAppear {
            model.isReferenceWindowOpen = true
            if model.referenceImage == nil {
                model.restoreSavedReferenceImageAsync()
            } else if model.referenceToneMode != .original {
                model.prepareReferenceToneImageAsync(for: model.referenceToneMode)
            }
        }
        .onChange(of: model.referenceToneMode) { _, mode in
            model.prepareReferenceToneImageAsync(for: mode)
        }
        .onDisappear {
            model.isReferenceWindowOpen = false
            model.evictReferenceCachesOnPanelClose()
        }
    }

    // MARK: - Top Floating Liquid Glass Toolbar

    private var topToolbar: some View {
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                if model.referenceImage == nil {
                    Label(StudioL10n.string("Referencia"), systemImage: "photo.on.rectangle.angled")
                        .font(LiquidGlassTokens.Typography.compactMedium)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                } else {
                    Button {
                        openReferenceImageSheet()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "photo.badge.plus")
                                .font(LiquidGlassTokens.Typography.compactSemibold)
                                .foregroundStyle(accentForeground)
                            Text(StudioL10n.string("Cambiar imagen…"))
                                .font(LiquidGlassTokens.Typography.compactSemibold)
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(LiquidGlassTokens.innerCardFill(for: colorScheme))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(LiquidGlassTokens.bezelRim(for: colorScheme), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
                    .help(StudioL10n.string("Cambiar imagen de referencia (PNG, JPEG, HEIC, WebP, TIFF)"))
                }

                Spacer(minLength: 4)

                toolbarToggleButton(
                    symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                    isActive: model.referenceFlipHorizontal,
                    help: StudioL10n.string("Volteo horizontal")
                ) {
                    model.referenceFlipHorizontal.toggle()
                }

                toolbarToggleButton(
                    symbol: "eyedropper.halffull",
                    isActive: model.isReferenceEyedropperActive,
                    help: StudioL10n.string("Cuentagotas físico (haz clic sobre la imagen o ⌥+clic para tomar una receta física)")
                ) {
                    model.isReferenceEyedropperActive.toggle()
                }

                toolbarToggleButton(
                    symbol: model.referenceAlwaysOnTop ? "pin.fill" : "pin",
                    isActive: model.referenceAlwaysOnTop,
                    help: model.referenceAlwaysOnTop
                        ? StudioL10n.string("Panel flotante siempre visible")
                        : StudioL10n.string("Panel en nivel normal")
                ) {
                    model.referenceAlwaysOnTop.toggle()
                }

                toolbarToggleButton(
                    symbol: "arrow.counterclockwise",
                    isActive: false,
                    help: StudioL10n.string("Restablecer zoom y encuadre (100 %)")
                ) {
                    model.resetReferenceView()
                }
            }

            // Traveling Liquid Glass Lens Value-Study Tone Mode Selector
            LiquidGlassSegmentedControl(
                options: Array(ReferenceToneMode.allCases),
                selection: $model.referenceToneMode,
                cornerRadius: 7.5,
                padding: 2.5,
                spacing: 3
            ) { mode, selected in
                Text(mode.label)
                    .font(selected ? LiquidGlassTokens.Typography.microSemibold : LiquidGlassTokens.Typography.microMedium)
                    .foregroundStyle(selected ? .primary : .secondary)
                    .padding(.vertical, 4)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .liquidGlassPanel(cornerRadius: 16, tone: .regular, interactive: false, shadowRadius: 12, shadowY: 4)
    }

    private func toolbarToggleButton(
        symbol: String,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            action()
        } label: {
            Image(systemName: symbol)
                .font(LiquidGlassTokens.Typography.labelSemibold)
                .frame(width: 27, height: 25)
                .liquidGlassCard(cornerRadius: 8, isSelected: isActive, accent: accentForeground)
                .foregroundStyle(isActive ? accentForeground : .primary)
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    // MARK: - Reference Canvas Viewport (100 % Untouched Display P3 Color Fidelity)

    private var imageViewport: some View {
        let viewportShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let hasImage = model.referenceImage != nil

        return GeometryReader { proxy in
            ZStack {
                if let nsImage = model.referenceImage {
                    // Strict 100 % opaque neutral Display P3 gallery mat strictly behind the photo
                    // (ZERO glass tint, blur, or refraction over the reference photograph).
                    neutralGalleryBacking

                    // Observe tone cache revision so off-main CoreImage tone renders swap in cleanly
                    // without ever running CoreImage synchronously on `@MainActor` inside `body`.
                    let _ = model.referenceToneCacheRevision
                    let cachedCG = model.cachedDisplayReferenceCGImage(for: model.referenceToneMode)
                    let displaySize = cachedCG.map { CGSize(width: $0.width, height: $0.height) } ?? nsImage.size
                    let fittedRect = aspectFitRect(imageSize: displaySize, in: proxy.size)

                    renderedReferenceImage(cachedCG: cachedCG, fallback: nsImage)
                        .frame(width: fittedRect.width, height: fittedRect.height)
                        // Opacity applies ONLY to the reference image, never the window chrome.
                        .opacity(model.referenceOpacity)
                        .scaleEffect(
                            x: (model.referenceFlipHorizontal ? -1.0 : 1.0) * model.referenceZoom,
                            y: model.referenceZoom
                        )
                        .offset(model.referencePanOffset)
                        .position(x: proxy.size.width * 0.5, y: proxy.size.height * 0.5)
                        .allowsHitTesting(false)

                    // Full-viewport interaction layer in exact `proxy.size` coordinates.
                    Color.clear
                        .contentShape(Rectangle())
                        .onAppear {
                            model.referenceLastViewportSize = proxy.size
                            model.referenceLastFittedSize = fittedRect.size
                        }
                        .onChange(of: proxy.size) { _, newSize in
                            let nextFit = aspectFitRect(imageSize: displaySize, in: newSize)
                            model.referenceLastViewportSize = newSize
                            model.referenceLastFittedSize = nextFit.size
                            model.referencePanOffset = StudioModel.clampedReferencePanOffset(
                                model.referencePanOffset,
                                fittedSize: nextFit.size,
                                zoom: model.referenceZoom,
                                viewportSize: newSize
                            )
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let optionHeld = NSEvent.modifierFlags.contains(.option)
                                    if model.isReferenceEyedropperActive || optionHeld {
                                        return
                                    }
                                    if model.referenceDragStartOffset == nil {
                                        model.referenceDragStartOffset = model.referencePanOffset
                                    }
                                    let start = model.referenceDragStartOffset ?? .zero
                                    let candidate = CGSize(
                                        width: start.width + value.translation.width,
                                        height: start.height + value.translation.height
                                    )
                                    model.referencePanOffset = StudioModel.clampedReferencePanOffset(
                                        candidate,
                                        fittedSize: fittedRect.size,
                                        zoom: model.referenceZoom,
                                        viewportSize: proxy.size
                                    )
                                }
                                .onEnded { value in
                                    let optionHeld = NSEvent.modifierFlags.contains(.option)
                                    let travel = hypot(value.translation.width, value.translation.height)
                                    if model.isReferenceEyedropperActive || (optionHeld && travel < 8) {
                                        sampleReferencePixel(
                                            at: value.location,
                                            viewSize: proxy.size,
                                            fittedRect: fittedRect
                                        )
                                    }
                                    model.referenceDragStartOffset = nil
                                }
                        )
                        .simultaneousGesture(
                            TapGesture(count: 2)
                                .onEnded {
                                    guard !model.isReferenceEyedropperActive else { return }
                                    let toggleZoom = {
                                        if abs(model.referenceZoom - 1.0) < 0.08 {
                                            model.referenceZoom = 2.0
                                            model.referencePanOffset = StudioModel.clampedReferencePanOffset(
                                                model.referencePanOffset,
                                                fittedSize: fittedRect.size,
                                                zoom: 2.0,
                                                viewportSize: proxy.size
                                            )
                                        } else {
                                            model.resetReferenceView()
                                        }
                                    }
                                    if reduceMotion {
                                        toggleZoom()
                                    } else {
                                        withAnimation(.snappy(duration: 0.18), toggleZoom)
                                    }
                                }
                        )
                        .simultaneousGesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    if model.referenceZoomAtGestureStart == nil {
                                        model.referenceZoomAtGestureStart = model.referenceZoom
                                    }
                                    let base = model.referenceZoomAtGestureStart ?? model.referenceZoom
                                    let nextZoom = min(max(base * value.magnification, 1.0), 4.0)
                                    model.referenceZoom = nextZoom
                                    model.referencePanOffset = StudioModel.clampedReferencePanOffset(
                                        model.referencePanOffset,
                                        fittedSize: fittedRect.size,
                                        zoom: nextZoom,
                                        viewportSize: proxy.size
                                    )
                                }
                                .onEnded { _ in
                                    model.referenceZoomAtGestureStart = nil
                                }
                        )

                    if model.isReferenceEyedropperActive {
                        VStack {
                            Spacer()
                            HStack(spacing: 5) {
                                Image(systemName: "eyedropper.halffull")
                                    .font(LiquidGlassTokens.Typography.captionSemibold)
                                    .foregroundStyle(accentForeground)
                                Text(StudioL10n.string("Haz clic para tomar receta física del pigmento"))
                                    .font(LiquidGlassTokens.Typography.captionMedium)
                                    .foregroundStyle(.primary)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5.5)
                            .liquidGlassCapsule(
                                tone: .regular,
                                tint: accentForeground.opacity(colorScheme == .dark ? 0.16 : 0.10),
                                interactive: false,
                                shadowRadius: 10,
                                shadowY: 3
                            )
                            .padding(.bottom, 10)
                        }
                        .allowsHitTesting(false)
                    }
                } else {
                    emptyDropPlaceholder
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .liquidGlassWell(cornerRadius: 12)
                }

                if model.isReferenceDropTargeted {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            accentForeground,
                            style: StrokeStyle(lineWidth: 2, dash: [6, 4])
                        )
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .clipShape(viewportShape)
            .overlay {
                if hasImage {
                    viewportShape
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $model.isReferenceDropTargeted) { providers in
                handleDroppedFileProviders(providers)
            }
        }
    }

    @ViewBuilder
    private func renderedReferenceImage(cachedCG: CGImage?, fallback: NSImage) -> some View {
        if let cg = cachedCG {
            Image(decorative: cg, scale: 1.0, orientation: .up)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        } else {
            Image(nsImage: fallback)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .saturation(model.referenceToneMode == .original ? 1.0 : 0.0)
        }
    }

    private var emptyDropPlaceholder: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.clear)
                    .frame(width: 58, height: 58)
                    .liquidGlassCircle(
                        tone: .regular,
                        tint: accentForeground.opacity(colorScheme == .dark ? 0.14 : 0.08),
                        interactive: false,
                        shadowRadius: 10,
                        shadowY: 3
                    )
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(accentForeground)
            }

            VStack(spacing: 4) {
                Text(StudioL10n.string("Imagen de referencia"))
                    .font(LiquidGlassTokens.Typography.panelHeading)
                    .foregroundStyle(.primary)
                Text(StudioL10n.string("Abre o arrastra una fotografía (PNG, JPEG, HEIC, WebP o TIFF) para estudiar valores y muestrear pigmentos."))
                    .font(LiquidGlassTokens.Typography.compactMedium)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 250)
            }

            Button {
                openReferenceImageSheet()
            } label: {
                Label(StudioL10n.string("Cargar imagen…"), systemImage: "folder")
                    .font(LiquidGlassTokens.Typography.labelSemibold)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
            }
            .liquidGlassNativeButton(prominent: true)
            .controlSize(.small)
        }
        .padding(20)
    }

    // MARK: - Bottom Floating Liquid Glass Footer: Split Swatch + ΔE, Opacity & Zoom Controls

    private var bottomControls: some View {
        VStack(spacing: 8) {
            if let sampledTarget = model.lastReferenceSampledColor,
               let achievedPhysical = model.lastReferenceAchievedColor,
               let deltaE = model.lastReferenceDeltaE {
                sampledComparisonBar(
                    target: sampledTarget,
                    achieved: achievedPhysical,
                    deltaE: deltaE
                )
            }

            AtelierSlider(
                title: StudioL10n.string("Opacidad imagen"),
                valueText: "\(Int((model.referenceOpacity * 100.0).rounded()))%",
                value: Binding(
                    get: { model.referenceOpacity },
                    set: { model.referenceOpacity = min(max($0, 0.25), 1.0) }
                ),
                range: 0.25...1.0,
                style: .ink
            )

            HStack(alignment: .bottom, spacing: 8) {
                AtelierSlider(
                    title: StudioL10n.string("Zoom"),
                    valueText: "",
                    value: Binding(
                        get: { model.referenceZoom },
                        set: { next in
                            let clampedZoom = min(max(next, 1.0), 4.0)
                            model.referenceZoom = clampedZoom
                            if model.referenceLastViewportSize.width > 0 && model.referenceLastFittedSize.width > 0 {
                                model.referencePanOffset = StudioModel.clampedReferencePanOffset(
                                    model.referencePanOffset,
                                    fittedSize: model.referenceLastFittedSize,
                                    zoom: clampedZoom,
                                    viewportSize: model.referenceLastViewportSize
                                )
                            }
                        }
                    ),
                    range: 1.0...4.0,
                    style: .water,
                    accessibilityValueText: "\(Int((model.referenceZoom * 100.0).rounded()))%"
                )

                Button {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    model.resetReferenceView()
                } label: {
                    Text(verbatim: "\(Int((model.referenceZoom * 100.0).rounded()))%")
                        .font(LiquidGlassTokens.Typography.monoCaptionSemibold)
                        .monospacedDigit()
                        .foregroundStyle(isZoomOrPanModified ? accentForeground : .secondary)
                        .frame(minWidth: 34)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    LiquidGlassTokens.innerCardFill(
                                        for: colorScheme,
                                        isSelected: isZoomOrPanModified,
                                        accent: accentForeground
                                    )
                                )
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    LiquidGlassTokens.bezelRim(
                                        for: colorScheme,
                                        accent: accentForeground,
                                        isSelected: isZoomOrPanModified
                                    ),
                                    lineWidth: isZoomOrPanModified ? 0.9 : 0.7
                                )
                        )
                }
                .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.94))
                .help(StudioL10n.string("Restablecer zoom al 100 % y centrar la imagen"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9.5)
        .liquidGlassPanel(cornerRadius: 16, tone: .regular, interactive: false, shadowRadius: 12, shadowY: 4)
    }

    private func sampledComparisonBar(target: Color, achieved: Color, deltaE: Double) -> some View {
        let badgeTint: Color = deltaE <= 3.0
            ? LiquidGlassTokens.Palette.healthyGreen(for: colorScheme, contrast: colorSchemeContrast)
            : (deltaE <= 7.0
                ? LiquidGlassTokens.Palette.warningAmber(for: colorScheme, contrast: colorSchemeContrast)
                : LiquidGlassTokens.Palette.destructive(for: colorScheme, contrast: colorSchemeContrast))
        return HStack(spacing: 8) {
            // Pure Display P3 split swatch dot (left = sampled target, right = achieved physical mix)
            HStack(spacing: 0) {
                target
                achieved
            }
            .frame(width: 18, height: 18)
            .clipShape(Circle())
            .overlay(
                Rectangle()
                    .fill(Color.white.opacity(0.70))
                    .frame(width: 0.75)
            )
            .overlay(
                Circle()
                    .strokeBorder(Color.white.opacity(0.75), lineWidth: 0.9)
            )
            .shadow(color: .black.opacity(0.22), radius: 2)
            .help(StudioL10n.string("Izquierda: color muestreado de la imagen · Derecha: mezcla física real de pigmentos"))

            VStack(alignment: .leading, spacing: 1) {
                Text(model.activeRecipeTitle)
                    .font(LiquidGlassTokens.Typography.captionSemibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(model.activeRecipeSubtitle)
                    .font(LiquidGlassTokens.Typography.nano)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Text("ΔE \(deltaE.formatted(.number.precision(.fractionLength(1))))")
                .font(LiquidGlassTokens.Typography.monoCaptionSemibold)
                .monospacedDigit()
                .foregroundStyle(badgeTint)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(badgeTint.opacity(colorScheme == .dark ? 0.22 : 0.14), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(badgeTint.opacity(0.45), lineWidth: 0.7)
                )
                .help(StudioL10n.string("Error perceptual CIE76 entre el objetivo muestreado y la mezcla física conseguida"))
        }
        .padding(.horizontal, 8.5)
        .padding(.vertical, 5.5)
        .liquidGlassCard(cornerRadius: 10)
    }

    // MARK: - Non-Blocking Sheet File Picker, Drop & Cached 5×5 Display P3 Sampling

    private func openReferenceImageSheet() {
        let panel = NSOpenPanel()
        panel.title = StudioL10n.string("Elegir imagen de referencia")
        panel.prompt = StudioL10n.string("Abrir")
        panel.allowedContentTypes = Self.supportedImageTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        let targetModel = model
        let sheetWindow = NSApplication.shared.windows.first(where: { $0.identifier?.rawValue == "reference-panel" })
            ?? NSApplication.shared.windows.first(where: { $0.identifier?.rawValue.hasPrefix("reference") == true })
            ?? NSApplication.shared.mainWindow

        if let sheetWindow {
            panel.beginSheetModal(for: sheetWindow) { response in
                guard response == .OK, let url = panel.url else { return }
                Task { @MainActor in
                    targetModel.loadReferenceImageAsync(from: url, persistBookmark: true)
                }
            }
        } else {
            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                Task { @MainActor in
                    targetModel.loadReferenceImageAsync(from: url, persistBookmark: true)
                }
            }
        }
    }

    private func handleDroppedFileProviders(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        let targetModel = model
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let resolvedURL: URL?
            if let data = item as? Data {
                resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
            } else if let url = item as? URL {
                resolvedURL = url
            } else {
                resolvedURL = nil
            }
            guard let url = resolvedURL else { return }
            Task { @MainActor in
                targetModel.loadReferenceImageAsync(from: url, persistBookmark: true)
            }
        }
        return true
    }

    private func aspectFitRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: (containerSize.width - w) * 0.5,
            y: (containerSize.height - h) * 0.5,
            width: w,
            height: h
        )
    }

    private func sampleReferencePixel(
        at location: CGPoint,
        viewSize: CGSize,
        fittedRect: CGRect
    ) {
        guard fittedRect.width > 1, fittedRect.height > 1 else { return }
        let centerX = viewSize.width * 0.5
        let centerY = viewSize.height * 0.5

        // Invert pan, zoom, and horizontal flip around viewport center.
        var localX = (location.x - centerX - model.referencePanOffset.width) / max(model.referenceZoom, 0.1)
        let localY = (location.y - centerY - model.referencePanOffset.height) / max(model.referenceZoom, 0.1)
        if model.referenceFlipHorizontal {
            localX = -localX
        }

        let normX = (localX + fittedRect.width * 0.5) / fittedRect.width
        let normY = (localY + fittedRect.height * 0.5) / fittedRect.height
        guard normX >= 0.0, normX <= 1.0, normY >= 0.0, normY <= 1.0 else { return }

        if model.sampleReferenceColor(atNormalized: CGPoint(x: normX, y: normY)) != nil {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }
    }
}
