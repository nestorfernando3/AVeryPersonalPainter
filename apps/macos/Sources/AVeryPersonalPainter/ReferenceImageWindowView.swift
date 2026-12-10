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
            model.restoreSavedReferenceImageIfAvailable()
        }
        // CRITICAL: `orderFront(nil)` — never `makeKeyAndOrderFront` — so keyboard shortcuts
        // and stylus focus stay anchored on the main studio canvas.
        targetPanel.orderFront(nil)
        model.isReferenceWindowOpen = true
    }

    func close() {
        panel?.close()
        model.isReferenceWindowOpen = false
    }

    func updateTheme(_ theme: StudioThemeChoice) {
        panel?.appearance = NSAppearance(named: theme == .lightStone ? .aqua : .darkAqua)
    }

    func updateLevel(alwaysOnTop: Bool) {
        panel?.level = alwaysOnTop ? .floating : .normal
    }

    func windowWillClose(_ notification: Notification) {
        model.isReferenceWindowOpen = false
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
        ]
        let created = NSPanel(
            contentRect: initialPanelFrame(relativeTo: mainWindow),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        created.title = "Imagen de referencia"
        created.identifier = NSUserInterfaceItemIdentifier("reference-panel")
        created.isFloatingPanel = true
        created.hidesOnDeactivate = false
        created.becomesKeyOnlyIfNeeded = true
        created.tabbingMode = .disallowed
        created.isReleasedWhenClosed = false
        created.minSize = NSSize(width: 320, height: 390)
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
        targetPanel.appearance = NSAppearance(
            named: model.studioTheme == .lightStone ? .aqua : .darkAqua
        )
    }

    private func initialPanelFrame(relativeTo mainWindow: NSWindow?) -> NSRect {
        let width: CGFloat = 368
        let height: CGFloat = 476
        if let mainFrame = mainWindow?.frame {
            let x = mainFrame.maxX - width - 24
            let y = mainFrame.maxY - height - 76
            return NSRect(x: x, y: y, width: width, height: height)
        }
        if let visible = NSScreen.main?.visibleFrame {
            let x = visible.maxX - width - 32
            let y = visible.maxY - height - 64
            return NSRect(x: x, y: y, width: width, height: height)
        }
        return NSRect(x: 960, y: 260, width: width, height: height)
    }
}

/// Keeps the hosting `NSPanel` floating level synced and guarantees `alphaValue = 1.0`
/// so panel titlebar and controls remain crisp regardless of image opacity.
private struct ReferencePanelConfigurator: NSViewRepresentable {
    let alwaysOnTop: Bool

    final class ConfigNSView: NSView {
        var alwaysOnTop: Bool = true

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyConfiguration()
        }

        func applyConfiguration() {
            guard let window else { return }
            window.tabbingMode = .disallowed
            window.level = alwaysOnTop ? .floating : .normal
            window.alphaValue = 1.0
            window.collectionBehavior.insert(.moveToActiveSpace)
        }
    }

    func makeNSView(context: Context) -> ConfigNSView {
        let view = ConfigNSView(frame: .zero)
        view.alwaysOnTop = alwaysOnTop
        return view
    }

    func updateNSView(_ nsView: ConfigNSView, context: Context) {
        nsView.alwaysOnTop = alwaysOnTop
        nsView.applyConfiguration()
    }
}

// MARK: - Reference Image Window View

/// Floating Reference Image panel (`Visualización → Imagen de referencia…`, `⇧⌘R`):
/// supports PNG/JPEG/HEIC/WebP/TIFF loading (sheet modal + bookmark persistence) & Finder drag-drop,
/// image-only Opacity (`25%..100%`), cached Value Study modes (`Color`, `Grises`, `3 tonos`, `5 tonos`),
/// Horizontal Flip, smooth non-exponential Pinch Zoom (`100%..400%`) + clamped Pan + Double-Click toggle,
/// and a cached 5×5 Linear Beer-Lambert Physical Eyedropper with honest Split Swatch + `ΔE`.
struct ReferenceImageWindowView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme

    private static let supportedImageTypes: [UTType] = [
        .png,
        .jpeg,
        .heic,
        .webP,
        .tiff,
    ]

    var body: some View {
        VStack(spacing: 0) {
            topToolbar

            Divider()

            imageViewport
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            bottomControls
        }
        .frame(minWidth: 320, minHeight: 390)
        .preferredColorScheme(model.studioTheme.colorScheme)
        .background(
            ReferencePanelConfigurator(alwaysOnTop: model.referenceAlwaysOnTop)
                .frame(width: 0, height: 0)
        )
        .onAppear {
            model.isReferenceWindowOpen = true
            if model.referenceImage == nil {
                model.restoreSavedReferenceImageIfAvailable()
            }
        }
        .onDisappear {
            model.isReferenceWindowOpen = false
        }
    }

    // MARK: - Top Compact Toolbar

    private var topToolbar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    openReferenceImageSheet()
                } label: {
                    Label(
                        model.referenceImage == nil ? "Cargar imagen…" : "Cambiar…",
                        systemImage: "photo.badge.plus"
                    )
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Abrir imagen de referencia (PNG, JPEG, HEIC, WebP, TIFF)")

                Spacer(minLength: 4)

                toolbarToggleButton(
                    symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                    isActive: model.referenceFlipHorizontal,
                    help: "Volteo horizontal"
                ) {
                    model.referenceFlipHorizontal.toggle()
                }

                toolbarToggleButton(
                    symbol: "eyedropper.halffull",
                    isActive: model.isReferenceEyedropperActive,
                    help: "Cuentagotas físico (haz clic sobre la imagen o ⌥+clic para tomar una receta física)"
                ) {
                    model.isReferenceEyedropperActive.toggle()
                }

                toolbarToggleButton(
                    symbol: model.referenceAlwaysOnTop ? "pin.fill" : "pin",
                    isActive: model.referenceAlwaysOnTop,
                    help: model.referenceAlwaysOnTop ? "Panel flotante siempre visible" : "Panel en nivel normal"
                ) {
                    model.referenceAlwaysOnTop.toggle()
                }

                toolbarToggleButton(
                    symbol: "arrow.counterclockwise",
                    isActive: false,
                    help: "Restablecer zoom y encuadre (100 %)"
                ) {
                    model.resetReferenceView()
                }
            }

            // Instant Value-Study Tone Mode Selector (Color / Grises / 3 tonos / 5 tonos)
            HStack(spacing: 3) {
                ForEach(ReferenceToneMode.allCases) { mode in
                    let selected = model.referenceToneMode == mode
                    Button {
                        model.referenceToneMode = mode
                    } label: {
                        Text(mode.label)
                            .font(.system(size: 9.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3.5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.16) : Color.clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(
                                        selected ? Color.accentColor.opacity(0.42) : Color.clear,
                                        lineWidth: 0.7
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2.5)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial)
    }

    private func toolbarToggleButton(
        symbol: String,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 26, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isActive ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.045))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isActive ? Color.accentColor.opacity(0.50) : Color.primary.opacity(0.08),
                            lineWidth: 0.7
                        )
                )
                .foregroundStyle(isActive ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Reference Canvas Viewport

    private var imageViewport: some View {
        GeometryReader { proxy in
            ZStack {
                // Neutral gallery backing (always opaque so only the image itself adjusts translucency)
                (colorScheme == .dark
                    ? Color(.displayP3, red: 0.13, green: 0.126, blue: 0.120, opacity: 1.0)
                    : Color(.displayP3, red: 0.91, green: 0.90, blue: 0.88, opacity: 1.0))

                if let nsImage = model.referenceImage {
                    let cachedCG = model.displayReferenceCGImage(for: model.referenceToneMode)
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
                                    withAnimation(.snappy(duration: 0.18)) {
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
                                    .font(.system(size: 10, weight: .semibold))
                                Text("Haz clic para tomar receta física del pigmento")
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 0.8)
                            )
                            .padding(.bottom, 10)
                        }
                        .allowsHitTesting(false)
                    }
                } else {
                    emptyDropPlaceholder
                }

                if model.isReferenceDropTargeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .clipped()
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
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.secondary)

            VStack(spacing: 4) {
                Text("Imagen de referencia")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("Abre o arrastra una fotografía (PNG, JPEG, HEIC, WebP o TIFF) para estudiar valores y muestrear pigmentos.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 250)
            }

            Button {
                openReferenceImageSheet()
            } label: {
                Label("Cargar imagen…", systemImage: "folder")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(20)
    }

    // MARK: - Bottom Footer: Honest Split Swatch + ΔE, Opacity & Zoom Controls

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
                title: "Opacidad imagen",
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
                    title: "Zoom",
                    valueText: "\(Int((model.referenceZoom * 100.0).rounded()))%",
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
                    style: .water
                )

                Button("100%") {
                    model.resetReferenceView()
                }
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: Capsule())
                .buttonStyle(.plain)
                .help("Restablecer zoom al 100 % y centrar la imagen")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial)
    }

    private func sampledComparisonBar(target: Color, achieved: Color, deltaE: Double) -> some View {
        let badgeTint: Color = deltaE <= 3.0 ? .green : (deltaE <= 7.0 ? .orange : .red)
        return HStack(spacing: 8) {
            // Split swatch dot: left half = sampled target, right half = achieved physical pigment mix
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
            .help("Izquierda: color muestreado de la imagen · Derecha: mezcla física real de pigmentos")

            VStack(alignment: .leading, spacing: 1) {
                Text(model.activeRecipeTitle)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(model.activeRecipeSubtitle)
                    .font(.system(size: 8.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Text(String(format: "ΔE %.1f", deltaE))
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(badgeTint)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(badgeTint.opacity(0.14), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(badgeTint.opacity(0.42), lineWidth: 0.7)
                )
                .help("Error perceptual CIE76 entre el objetivo muestreado y la mezcla física conseguida")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Non-Blocking Sheet File Picker, Drop & Cached 5×5 Display P3 Sampling

    private func openReferenceImageSheet() {
        let panel = NSOpenPanel()
        panel.title = "Elegir imagen de referencia"
        panel.prompt = "Abrir"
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
                    _ = targetModel.loadReferenceImage(from: url, persistBookmark: true)
                }
            }
        } else {
            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                Task { @MainActor in
                    _ = targetModel.loadReferenceImage(from: url, persistBookmark: true)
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
                _ = targetModel.loadReferenceImage(from: url, persistBookmark: true)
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
