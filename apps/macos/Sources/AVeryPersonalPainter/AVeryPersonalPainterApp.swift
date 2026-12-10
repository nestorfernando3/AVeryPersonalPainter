import AVeryPersonalPainterCore
import AppKit
import SwiftUI

@MainActor
final class StudioAppDelegate: NSObject, NSApplicationDelegate {
    weak var studioModel: StudioModel? {
        didSet {
            flushEarlyOpenURLsIntoModel()
        }
    }

    /// Explicitly tracks the single main studio window so auxiliary windows ("about*", "reference*")
    /// can never hijack window styling, metadata, or close/save prompts.
    weak var mainStudioWindow: NSWindow?

    /// Holds `.avpp` URLs only if macOS delivers `application(_:open:)` before `studioModel` is attached.
    private var earlyOpenURLs: [URL] = []

    func isAuxiliaryWindow(_ window: NSWindow) -> Bool {
        guard let raw = window.identifier?.rawValue else { return false }
        return raw.hasPrefix("about") || raw.hasPrefix("reference")
    }

    func registerMainStudioWindow(_ window: NSWindow) {
        guard !isAuxiliaryWindow(window), !(window is NSPanel) else { return }
        mainStudioWindow = window
        configureMainWindow(theme: studioModel?.studioTheme ?? .lightStone)
    }

    private func resolvedMainStudioWindow() -> NSWindow? {
        if let mainStudioWindow, !isAuxiliaryWindow(mainStudioWindow) {
            return mainStudioWindow
        }
        let discovered = NSApplication.shared.windows.first { win in
            !isAuxiliaryWindow(win) && !(win is NSPanel)
        }
        if let discovered {
            mainStudioWindow = discovered
        }
        return discovered
    }

    private func flushEarlyOpenURLsIntoModel() {
        guard !earlyOpenURLs.isEmpty, let model = studioModel else { return }
        let queued = earlyOpenURLs
        earlyOpenURLs.removeAll()
        model.enqueueOpenDocumentURLs(queued)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        flushEarlyOpenURLsIntoModel()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.configureMainWindow(theme: self.studioModel?.studioTheme ?? .lightStone)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let avppURLs = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "avpp" }
        guard !avppURLs.isEmpty else { return }

        guard let model = studioModel else {
            earlyOpenURLs.append(contentsOf: avppURLs)
            return
        }

        guard model.engineBridge.isAttached else {
            model.enqueueOpenDocumentURLs(avppURLs)
            return
        }

        // Warm open while engine is already attached: guard unsaved changes first.
        guard StudioFilePanels.confirmDiscardOrSaveIfNeeded(model: model) else {
            return
        }
        for url in avppURLs {
            model.loadDocument(from: url)
        }
    }

    func configureMainWindow(theme: StudioThemeChoice) {
        guard let window = resolvedMainStudioWindow() else { return }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.tabbingMode = .disallowed
        window.backgroundColor = theme.windowBackgroundColor
        window.appearance = NSAppearance(named: theme == .lightStone ? .aqua : .darkAqua)
        if let closeButton = window.standardWindowButton(.closeButton) {
            closeButton.target = self
            closeButton.action = #selector(handleMainWindowCloseButton(_:))
        }
        if let model = studioModel {
            updateMainWindowMetadata(
                title: model.documentDisplayTitle,
                isEdited: model.hasUnsavedChanges,
                representedURL: model.currentDocumentURL
            )
        }
        if !window.isKeyWindow && NSApplication.shared.keyWindow == nil {
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Routes `⌘W` cleanly: closes an auxiliary key window directly ("Acerca de" / "Imagen de referencia"),
    /// or performs the guarded close of the single main studio window.
    func performCloseActiveWindow() {
        if let keyWindow = NSApplication.shared.keyWindow, isAuxiliaryWindow(keyWindow) {
            keyWindow.performClose(nil)
            return
        }
        closeMainStudioWindow(usePerformClose: true)
    }

    @objc private func handleMainWindowCloseButton(_ sender: Any?) {
        if let senderWindow = (sender as? NSButton)?.window, isAuxiliaryWindow(senderWindow) {
            senderWindow.close()
            return
        }
        closeMainStudioWindow(usePerformClose: false)
    }

    private func closeMainStudioWindow(usePerformClose: Bool) {
        guard let window = resolvedMainStudioWindow() else { return }

        if let model = studioModel {
            guard StudioFilePanels.confirmDiscardOrSaveIfNeeded(model: model) else {
                return
            }
            model.hasUnsavedChanges = false
            model.prepareForCleanTermination()
        }

        // Close auxiliary windows (Reference / About) so quitting via closing the studio window is clean.
        for aux in NSApplication.shared.windows where isAuxiliaryWindow(aux) {
            aux.close()
        }

        if usePerformClose {
            window.performClose(nil)
        } else {
            window.close()
        }
    }

    func updateMainWindowMetadata(title: String, isEdited: Bool, representedURL: URL?) {
        guard let window = resolvedMainStudioWindow() else { return }
        window.title = title
        window.isDocumentEdited = isEdited
        window.representedURL = representedURL
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = studioModel else {
            return .terminateNow
        }
        guard StudioFilePanels.confirmDiscardOrSaveIfNeeded(model: model) else {
            return .terminateCancel
        }
        model.prepareForCleanTermination()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        studioModel?.prepareForCleanTermination()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

/// Captures the exact AppKit `NSWindow` hosting the main studio view without touching auxiliary windows.
private struct MainStudioWindowRegistrar: NSViewRepresentable {
    let onWindowAttached: @MainActor (NSWindow) -> Void

    final class RegistrarNSView: NSView {
        var onWindowAttached: (@MainActor (NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onWindowAttached?(window)
            }
        }
    }

    func makeNSView(context: Context) -> RegistrarNSView {
        let view = RegistrarNSView(frame: .zero)
        view.onWindowAttached = onWindowAttached
        return view
    }

    func updateNSView(_ nsView: RegistrarNSView, context: Context) {
        nsView.onWindowAttached = onWindowAttached
        if let window = nsView.window {
            onWindowAttached(window)
        }
    }
}

@main
struct AVeryPersonalPainterApp: App {
    @NSApplicationDelegateAdaptor(StudioAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    private let model = StudioModel()

    init() {
        appDelegate.studioModel = model
        model.onThemeChanged = { [weak appDelegate] theme in
            appDelegate?.configureMainWindow(theme: theme)
        }
        model.onWindowMetadataChanged = { [weak appDelegate, weak model] title, isEdited in
            appDelegate?.updateMainWindowMetadata(
                title: title,
                isEdited: isEdited,
                representedURL: model?.currentDocumentURL
            )
        }
    }

    var body: some Scene {
        Window("AVeryPersonalPainter", id: "studio") {
            StudioView(model: model)
                .background(
                    MainStudioWindowRegistrar { window in
                        appDelegate.registerMainStudioWindow(window)
                    }
                    .frame(width: 0, height: 0)
                )
                .onAppear {
                    appDelegate.studioModel = model
                    appDelegate.configureMainWindow(theme: model.studioTheme)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            // MARK: AVeryPersonalPainter (App Menu)
            CommandGroup(replacing: .appInfo) {
                Button("Acerca de AVeryPersonalPainter") {
                    openWindow(id: "about")
                }
            }

            CommandGroup(replacing: .appSettings) {
                Button("Preferencias del estudio…") {
                    model.openPreferences()
                }
                .keyboardShortcut(",", modifiers: [.command])
            }

            // MARK: Archivo
            CommandGroup(replacing: .newItem) {
                Button("Nuevo pliego…") {
                    model.isNewDocumentSheetOpen = true
                }
                .keyboardShortcut("n", modifiers: [.command])

                Button("Abrir .avpp…") {
                    StudioFilePanels.openAvppDocument(model: model)
                }
                .keyboardShortcut("o", modifiers: [.command])

                Menu("Abrir reciente") {
                    if model.recentDocumentURLs.isEmpty {
                        Button("Sin obras recientes") {}
                            .disabled(true)
                    } else {
                        ForEach(model.recentDocumentURLs, id: \.self) { url in
                            Button(url.deletingPathExtension().lastPathComponent) {
                                StudioFilePanels.openRecentDocument(url: url, model: model)
                            }
                        }
                        Divider()
                        Button("Limpiar recientes") {
                            model.clearRecentDocuments()
                        }
                    }
                }
            }

            CommandGroup(replacing: .saveItem) {
                Button("Guardar .avpp") {
                    StudioFilePanels.saveAvppDocument(model: model, forceSaveAs: false)
                }
                .keyboardShortcut("s", modifiers: [.command])

                Button("Guardar como…") {
                    StudioFilePanels.saveAvppDocument(model: model, forceSaveAs: true)
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Button("Volver a lo guardado") {
                    StudioFilePanels.revertToSavedDocument(model: model)
                }
                .disabled(model.currentDocumentURL == nil || !model.hasUnsavedChanges)

                Divider()

                Button("Exportar imagen…") {
                    model.isExportImageSheetOpen = true
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])

                Divider()

                Button("Cerrar ventana") {
                    appDelegate.performCloseActiveWindow()
                }
                .keyboardShortcut("w", modifiers: [.command])
            }

            CommandGroup(replacing: .printItem) {}

            // MARK: Edición
            CommandGroup(replacing: .undoRedo) {
                Button("Deshacer") {
                    model.undo()
                }
                .keyboardShortcut("z", modifiers: [.command])
                .disabled(!model.telemetry.canUndo)

                Button("Rehacer") {
                    model.redo()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.telemetry.canRedo)
            }

            CommandGroup(replacing: .pasteboard) {}

            CommandGroup(after: .undoRedo) {
                Divider()

                Button("Limpiar capa activa") {
                    model.clearCanvas()
                }
            }

            // MARK: Visualización (Native macOS View Menu — Zero Duplicate "Vista")
            CommandGroup(after: .toolbar) {
                Button("Acercar") {
                    model.zoomIn()
                }
                .keyboardShortcut("=", modifiers: [.command])

                Button("Alejar") {
                    model.zoomOut()
                }
                .keyboardShortcut("-", modifiers: [.command])

                Button("Ajustar a ventana") {
                    model.resetCamera()
                }
                .keyboardShortcut("0", modifiers: [.command])

                Button("Tamaño real 100 %") {
                    model.zoomToActualSize()
                }
                .keyboardShortcut("1", modifiers: [.command])

                Divider()

                Button("Rotar −15°") {
                    model.rotateBy(degrees: -15.0)
                }
                .keyboardShortcut("[", modifiers: [.command, .option])

                Button("Rotar +15°") {
                    model.rotateBy(degrees: 15.0)
                }
                .keyboardShortcut("]", modifiers: [.command, .option])

                Button("Restablecer rotación 0°") {
                    model.resetRotation()
                }
                .keyboardShortcut("0", modifiers: [.command, .option])

                Button("Volteo espejo horizontal") {
                    model.toggleFlipX()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])

                Divider()

                Menu("Tema del estudio") {
                    ForEach(StudioThemeChoice.allCases) { theme in
                        Toggle(theme.label, isOn: Binding(
                            get: { model.studioTheme == theme },
                            set: { if $0 { model.studioTheme = theme } }
                        ))
                    }
                }

                Menu("Posición de la barra") {
                    Toggle("Barra izquierda", isOn: Binding(
                        get: { model.handedness == .rightHanded },
                        set: { if $0 { model.handedness = .rightHanded } }
                    ))
                    Toggle("Barra derecha", isOn: Binding(
                        get: { model.handedness == .leftHanded },
                        set: { if $0 { model.handedness = .leftHanded } }
                    ))
                }

                Toggle("Mapa de humedad", isOn: Binding(
                    get: { model.renderMoistureMap },
                    set: { model.renderMoistureMap = $0 }
                ))

                Divider()

                Button("Imagen de referencia…") {
                    openWindow(id: "reference")
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Toggle("Modo enfoque", isOn: Binding(
                    get: { model.isFocusMode },
                    set: { _ in model.toggleFocusMode() }
                ))

                Toggle("HUD de telemetría", isOn: Binding(
                    get: { model.showTelemetryHUD },
                    set: { model.showTelemetryHUD = $0 }
                ))
            }

            // MARK: Capas
            CommandMenu("Capas") {
                Button("Nueva capa") {
                    model.addLayer()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Button("Duplicar capa activa") {
                    model.duplicateActiveLayer()
                }
                .keyboardShortcut("j", modifiers: [.command])
                .disabled(model.layers.isEmpty)

                Button("Eliminar capa activa") {
                    model.deleteActiveLayer()
                }
                .disabled(model.layers.count <= 1)

                Button("Fusionar hacia abajo") {
                    model.mergeActiveLayerDown()
                }
                .keyboardShortcut("e", modifiers: [.command])
                .disabled(model.activeLayerIndex <= 0)

                Divider()

                Button("Subir capa") {
                    model.moveActiveLayer(delta: 1)
                }
                .disabled(model.activeLayerIndex >= model.layers.count - 1)

                Button("Bajar capa") {
                    model.moveActiveLayer(delta: -1)
                }
                .disabled(model.activeLayerIndex <= 0)

                Divider()

                Button(model.activeLayer?.visible == false ? "Mostrar capa activa" : "Ocultar capa activa") {
                    model.toggleActiveLayerVisibility()
                }
                .disabled(model.activeLayer == nil)

                Button(model.activeLayer?.locked == true ? "Desbloquear capa activa" : "Bloquear capa activa") {
                    model.toggleActiveLayerLock()
                }
                .disabled(model.activeLayer == nil)

                Divider()

                Button("Secar capa al instante") {
                    model.dryInstantly()
                }
                .keyboardShortcut("d", modifiers: [.command])

                Button("Humedecer toda la capa") {
                    model.wetEntireSupport()
                }
            }

            // MARK: Útiles (18 Curated Physical Studio Instruments)
            CommandMenu("Útiles") {
                Button("Galería de útiles") {
                    model.toggleBrushGallery()
                }

                Button("Dinámica del útil…") {
                    if model.isFocusMode {
                        model.isFocusMode = false
                    }
                    model.isBrushDynamicsPopoverOpen = true
                }

                Divider()

                Menu("Acuarela · \(ToolChoice.watercolorTools.count)") {
                    ForEach(ToolChoice.watercolorTools) { tool in
                        Toggle(tool.name, isOn: Binding(
                            get: { model.selectedTool == tool },
                            set: { if $0 { model.selectTool(tool) } }
                        ))
                    }
                }

                Menu("Gouache y Tinta · \(ToolChoice.gouacheInkTools.count)") {
                    ForEach(ToolChoice.gouacheInkTools) { tool in
                        Toggle(tool.name, isOn: Binding(
                            get: { model.selectedTool == tool },
                            set: { if $0 { model.selectTool(tool) } }
                        ))
                    }
                }

                Menu("Grafito y Secos · \(ToolChoice.dryMediaTools.count)") {
                    ForEach(ToolChoice.dryMediaTools) { tool in
                        Toggle(tool.name, isOn: Binding(
                            get: { model.selectedTool == tool },
                            set: { if $0 { model.selectTool(tool) } }
                        ))
                    }
                }

                Divider()

                Button("Aumentar tamaño") {
                    model.adjustBrushSize(byMultiplier: 1.15)
                }

                Button("Reducir tamaño") {
                    model.adjustBrushSize(byMultiplier: 1.0 / 1.15)
                }

                Button("Muestreo físico del lienzo") {
                    model.requestPhysicalCanvasSample()
                }
                .keyboardShortcut("i", modifiers: [.command, .option])

                Divider()

                Menu("Estabilización") {
                    Toggle("Directo 1€", isOn: Binding(
                        get: { model.stabilization == .directOneEuro },
                        set: { if $0 { model.stabilization = .directOneEuro } }
                    ))
                    Toggle("Suave circular", isOn: Binding(
                        get: { model.stabilization == .smoothCircular },
                        set: { if $0 { model.stabilization = .smoothCircular } }
                    ))
                }
            }

            // MARK: Paleta
            CommandMenu("Paleta") {
                Button(model.isPaletteOpen ? "Ocultar Paleta física" : "Mostrar Paleta física") {
                    model.togglePalette()
                }

                Menu("Estuche de pigmentos") {
                    ForEach(PigmentSetChoice.allCases) { set in
                        Toggle(set.shortLabel, isOn: Binding(
                            get: { model.selectedPigmentSet == set },
                            set: { if $0 { model.selectedPigmentSet = set } }
                        ))
                    }
                }

                Divider()

                Button("Vaso de agua · Enjuagar útil") {
                    model.rinseBrush()
                }

                Divider()

                Menu("Modo de mesa de mezcla") {
                    ForEach(MixingTrayModeChoice.allCases) { mode in
                        Toggle(mode.menuLabel, isOn: Binding(
                            get: { model.mixingTrayMode == mode },
                            set: { if $0 { model.mixingTrayMode = mode } }
                        ))
                    }
                }

                Button("Limpiar mesa de mezcla") {
                    model.clearMixingTray()
                }
            }

            // MARK: Soporte
            CommandMenu("Soporte") {
                Menu("Papel de algodón") {
                    ForEach(SupportKindChoice.allCases) { kind in
                        Toggle(kind.label, isOn: Binding(
                            get: { model.supportKind == kind },
                            set: { if $0 { model.setSupport(kind: kind) } }
                        ))
                    }
                }

                Divider()

                Toggle("Pausar secado", isOn: Binding(
                    get: { model.dryingPaused },
                    set: { model.dryingPaused = $0 }
                ))

                Button("Restablecer inclinación 0°") {
                    model.resetGravity()
                }
            }

            // MARK: Ayuda
            CommandGroup(replacing: .help) {
                Button("Guía del estudio y atajos…") {
                    model.isShortcutsGuideOpen = true
                }
                .keyboardShortcut("/", modifiers: [.command])
            }
        }

        Window("Acerca de AVeryPersonalPainter", id: "about") {
            AboutView(model: model)
                .preferredColorScheme(model.studioTheme.colorScheme)
        }
        .windowResizability(.contentSize)

        Window("Imagen de referencia", id: "reference") {
            ReferenceImageWindowView(model: model)
                .preferredColorScheme(model.studioTheme.colorScheme)
        }
        .defaultSize(width: 360, height: 440)
    }
}
