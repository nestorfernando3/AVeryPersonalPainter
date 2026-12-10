import AppKit
import SwiftUI

@MainActor
final class StudioAppDelegate: NSObject, NSApplicationDelegate {
    weak var studioModel: StudioModel?
    private var pendingOpenURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.configureMainWindow(theme: self.studioModel?.studioTheme ?? .lightStone)
            if !self.pendingOpenURLs.isEmpty, let model = self.studioModel {
                for url in self.pendingOpenURLs where url.pathExtension.lowercased() == "avpp" {
                    model.loadDocument(from: url)
                }
                self.pendingOpenURLs.removeAll()
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let model = studioModel, model.engineBridge.isAttached else {
            pendingOpenURLs.append(contentsOf: urls)
            return
        }
        for url in urls where url.pathExtension.lowercased() == "avpp" {
            model.loadDocument(from: url)
        }
    }

    func configureMainWindow(theme: StudioThemeChoice) {
        for window in NSApplication.shared.windows where window.identifier?.rawValue != "about" {
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = false
            window.backgroundColor = theme.windowBackgroundColor
            window.appearance = NSAppearance(named: theme == .lightStone ? .aqua : .darkAqua)
        }
        NSApplication.shared.windows.first?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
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
    }

    var body: some Scene {
        WindowGroup("AVeryPersonalPainter") {
            StudioView(model: model)
                .onAppear {
                    appDelegate.studioModel = model
                    appDelegate.configureMainWindow(theme: model.studioTheme)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("Acerca de AVeryPersonalPainter") {
                    openWindow(id: "about")
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("Nuevo pliego…") {
                    model.isNewDocumentSheetOpen = true
                }
                .keyboardShortcut("n", modifiers: [.command])

                Button("Abrir .avpp…") {
                    StudioFilePanels.openAvppDocument(model: model)
                }
                .keyboardShortcut("o", modifiers: [.command])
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

                Divider()

                Button("Exportar imagen…") {
                    model.isExportImageSheetOpen = true
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            }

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

            CommandMenu("Estudio") {
                Button("Paleta física (P)") {
                    model.togglePalette()
                }

                Button("Vaso de agua · Enjuagar útil (W)") {
                    model.rinseBrush()
                }

                Divider()

                Button("Secar capa al instante (D)") {
                    model.dryInstantly()
                }
                .keyboardShortcut("d", modifiers: [.command])

                Button(model.dryingPaused ? "Reanudar secado" : "Pausar secado") {
                    model.dryingPaused.toggle()
                }

                Button("Humedecer todo el soporte") {
                    model.wetEntireSupport()
                }

                Divider()

                Button("Aumentar tamaño (])") {
                    model.adjustBrushSize(byMultiplier: 1.15)
                }

                Button("Reducir tamaño ([)") {
                    model.adjustBrushSize(byMultiplier: 1.0 / 1.15)
                }

                Divider()

                Button("Restablecer inclinación 0°") {
                    model.resetGravity()
                }

                Button("Limpiar capa activa") {
                    model.clearCanvas()
                }
            }

            CommandMenu("Vista") {
                Button("Restablecer vista y rotación 0° (0)") {
                    model.resetCamera()
                }
                .keyboardShortcut("0", modifiers: [.command])

                Button("Volteo espejo horizontal (F)") {
                    model.toggleFlipX()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])

                Toggle("Mapa de humedad", isOn: Binding(
                    get: { model.renderMoistureMap },
                    set: { model.renderMoistureMap = $0 }
                ))

                Toggle("Modo enfoque (Tab)", isOn: Binding(
                    get: { model.isFocusMode },
                    set: { _ in model.toggleFocusMode() }
                ))

                Toggle("HUD de telemetría", isOn: Binding(
                    get: { model.showTelemetryHUD },
                    set: { model.showTelemetryHUD = $0 }
                ))
            }
        }

        Window("Acerca de AVeryPersonalPainter", id: "about") {
            AboutView(model: model)
                .preferredColorScheme(model.studioTheme.colorScheme)
        }
        .windowResizability(.contentSize)
    }
}
