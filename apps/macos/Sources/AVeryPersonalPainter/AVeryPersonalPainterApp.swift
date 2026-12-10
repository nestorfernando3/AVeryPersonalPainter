import AppKit
import SwiftUI

@MainActor
final class StudioAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)

        DispatchQueue.main.async {
            if let window = NSApplication.shared.windows.first {
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.isMovableByWindowBackground = false
                window.backgroundColor = NSColor(
                    displayP3Red: 0.16,
                    green: 0.155,
                    blue: 0.145,
                    alpha: 1.0
                )
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct AVeryPersonalPainterApp: App {
    @NSApplicationDelegateAdaptor(StudioAppDelegate.self) private var appDelegate
    private let model = StudioModel()

    var body: some Scene {
        WindowGroup("AVeryPersonalPainter") {
            StudioView(model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandMenu("Estudio") {
                Button("Secar al instante (D)") {
                    model.dryInstantly()
                }
                .keyboardShortcut("d", modifiers: [.command])

                Button(model.dryingPaused ? "Reanudar secado" : "Pausar secado") {
                    model.dryingPaused.toggle()
                }

                Button("Mojar todo el soporte") {
                    model.wetEntireSupport()
                }

                Divider()

                Button("Alternar Pincel de Agua (W)") {
                    model.toggleRoundAndWaterBrush()
                }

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

                Button("Limpiar soporte") {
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
    }
}
