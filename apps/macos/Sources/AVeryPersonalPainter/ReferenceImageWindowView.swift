import AVeryPersonalPainterCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Configures the dedicated floating Reference Image `NSWindow` (`id: "reference"`):
/// floating level, non-tabbable utility ergonomics, and live window translucency.
private struct ReferenceWindowConfigurator: NSViewRepresentable {
    let alwaysOnTop: Bool
    let windowOpacity: Double

    final class ConfigNSView: NSView {
        var alwaysOnTop: Bool = true
        var windowOpacity: Double = 1.0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyConfiguration()
        }

        func applyConfiguration() {
            guard let window else { return }
            window.tabbingMode = .disallowed
            window.level = alwaysOnTop ? .floating : .normal
            window.collectionBehavior.insert(.moveToActiveSpace)
            window.alphaValue = CGFloat(min(max(windowOpacity, 0.25), 1.0))
        }
    }

    func makeNSView(context: Context) -> ConfigNSView {
        let view = ConfigNSView(frame: .zero)
        view.alwaysOnTop = alwaysOnTop
        view.windowOpacity = windowOpacity
        return view
    }

    func updateNSView(_ nsView: ConfigNSView, context: Context) {
        nsView.alwaysOnTop = alwaysOnTop
        nsView.windowOpacity = windowOpacity
        nsView.applyConfiguration()
    }
}

/// Dedicated floating Reference Image window (`Visualización → Imagen de referencia…`, `⇧⌘R`):
/// supports PNG/JPEG/HEIC/WebP/TIFF loading & Finder drag-drop, live Opacity (`25%..100%`),
/// Grayscale value-study mode, Horizontal Flip, Zoom (`100%..400%`) + Pan + Reset, and a
/// Physical Eyedropper (`Cuentagotas físico`) that reads exact Display P3 pixels and maps them
/// into a real watercolor pigment recipe in the studio.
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
        .frame(minWidth: 300, minHeight: 340)
        .background(
            ReferenceWindowConfigurator(
                alwaysOnTop: model.referenceAlwaysOnTop,
                windowOpacity: model.referenceOpacity
            )
            .frame(width: 0, height: 0)
        )
        .onAppear {
            model.isReferenceWindowOpen = true
        }
        .onDisappear {
            model.isReferenceWindowOpen = false
        }
    }

    // MARK: - Top Compact Toolbar

    private var topToolbar: some View {
        HStack(spacing: 6) {
            Button {
                openReferenceImagePanel()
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
                symbol: "circle.lefthalf.filled",
                isActive: model.referenceGrayscale,
                help: "Escala de grises (estudio de valores)"
            ) {
                model.referenceGrayscale.toggle()
            }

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
                help: "Cuentagotas físico (haz clic sobre la imagen para tomar una receta de pigmentos)"
            ) {
                model.isReferenceEyedropperActive.toggle()
            }

            if let sampled = model.lastReferenceSampledColor {
                Circle()
                    .fill(sampled)
                    .frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.65), lineWidth: 0.9))
                    .shadow(color: .black.opacity(0.20), radius: 2)
                    .help("Último tono muestreado desde la referencia")
            }

            toolbarToggleButton(
                symbol: model.referenceAlwaysOnTop ? "pin.fill" : "pin",
                isActive: model.referenceAlwaysOnTop,
                help: model.referenceAlwaysOnTop ? "Ventana flotante siempre visible" : "Ventana en nivel normal"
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
                // Neutral gallery backing
                (colorScheme == .dark
                    ? Color(.displayP3, red: 0.13, green: 0.126, blue: 0.120, opacity: 1.0)
                    : Color(.displayP3, red: 0.91, green: 0.90, blue: 0.88, opacity: 1.0))

                if let nsImage = model.referenceImage {
                    let fittedRect = aspectFitRect(imageSize: nsImage.size, in: proxy.size)

                    Image(nsImage: nsImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: fittedRect.width, height: fittedRect.height)
                        .saturation(model.referenceGrayscale ? 0.0 : 1.0)
                        .scaleEffect(
                            x: (model.referenceFlipHorizontal ? -1.0 : 1.0) * model.referenceZoom,
                            y: model.referenceZoom
                        )
                        .offset(model.referencePanOffset)
                        .position(x: proxy.size.width * 0.5, y: proxy.size.height * 0.5)
                        .allowsHitTesting(false)

                    // Full-viewport interaction overlay so DragGesture.location is guaranteed
                    // to be in exact `proxy.size` viewport coordinates.
                    Color.clear
                        .contentShape(Rectangle())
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
                                    model.referencePanOffset = CGSize(
                                        width: start.width + value.translation.width,
                                        height: start.height + value.translation.height
                                    )
                                }
                                .onEnded { value in
                                    let optionHeld = NSEvent.modifierFlags.contains(.option)
                                    let travel = hypot(value.translation.width, value.translation.height)
                                    if model.isReferenceEyedropperActive || (optionHeld && travel < 8) {
                                        sampleReferencePixel(
                                            at: value.location,
                                            viewSize: proxy.size,
                                            fittedRect: fittedRect,
                                            image: nsImage
                                        )
                                    }
                                    model.referenceDragStartOffset = nil
                                }
                        )
                        .gesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    let next = min(max(model.referenceZoom * value.magnification, 1.0), 4.0)
                                    model.referenceZoom = next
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
                openReferenceImagePanel()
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

    // MARK: - Bottom Opacity & Zoom Controls

    private var bottomControls: some View {
        VStack(spacing: 8) {
            AtelierSlider(
                title: "Opacidad",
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
                        set: { model.referenceZoom = min(max($0, 1.0), 4.0) }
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

    // MARK: - File Open, Drop & Exact Display P3 Pixel Sampling

    private func openReferenceImagePanel() {
        let panel = NSOpenPanel()
        panel.title = "Elegir imagen de referencia"
        panel.prompt = "Abrir"
        panel.allowedContentTypes = Self.supportedImageTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        if panel.runModal() == .OK, let url = panel.url {
            loadReferenceImage(from: url)
        }
    }

    private func loadReferenceImage(from url: URL) {
        guard let img = NSImage(contentsOf: url) else {
            model.showToast(message: "No se pudo cargar la imagen", detail: url.lastPathComponent)
            return
        }
        model.referenceImage = img
        model.referenceImageURL = url
        model.resetReferenceView()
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
                guard let img = NSImage(contentsOf: url) else {
                    targetModel.showToast(message: "No se pudo cargar la imagen", detail: url.lastPathComponent)
                    return
                }
                targetModel.referenceImage = img
                targetModel.referenceImageURL = url
                targetModel.resetReferenceView()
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
        fittedRect: CGRect,
        image: NSImage
    ) {
        guard fittedRect.width > 1, fittedRect.height > 1 else { return }
        let centerX = viewSize.width * 0.5
        let centerY = viewSize.height * 0.5

        // Invert pan, zoom, and horizontal flip around viewport center
        var localX = (location.x - centerX - model.referencePanOffset.width) / max(model.referenceZoom, 0.1)
        let localY = (location.y - centerY - model.referencePanOffset.height) / max(model.referenceZoom, 0.1)
        if model.referenceFlipHorizontal {
            localX = -localX
        }

        let normX = (localX + fittedRect.width * 0.5) / fittedRect.width
        let normY = (localY + fittedRect.height * 0.5) / fittedRect.height
        guard normX >= 0.0, normX <= 1.0, normY >= 0.0, normY <= 1.0 else { return }

        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return }

        let px = min(max(Int((normX * Double(rep.pixelsWide)).rounded(.down)), 0), rep.pixelsWide - 1)
        let py = min(max(Int((normY * Double(rep.pixelsHigh)).rounded(.down)), 0), rep.pixelsHigh - 1)

        guard let rawColor = rep.colorAt(x: px, y: py),
              let p3 = rawColor.usingColorSpace(.displayP3) else {
            return
        }

        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        model.applyReferenceSampledColor(
            displayP3Red: Float(p3.redComponent),
            green: Float(p3.greenComponent),
            blue: Float(p3.blueComponent)
        )
    }
}
