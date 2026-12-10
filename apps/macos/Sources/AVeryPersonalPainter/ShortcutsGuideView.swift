import SwiftUI

private struct ShortcutRow: Identifiable {
    let id = UUID()
    let keys: String
    let label: String
}

/// Calm, museum-grade 2-column Atelier Shortcuts & Gestures reference sheet (`⌘/`).
struct ShortcutsGuideView: View {
    @Binding var isPresented: Bool

    private let brushShortcuts: [ShortcutRow] = [
        ShortcutRow(keys: "B", label: "Abrir o cerrar la Galería de 18 útiles"),
        ShortcutRow(keys: "1 – 6", label: "Cambiar entre los 6 útiles favoritos"),
        ShortcutRow(keys: "[  /  ]", label: "Reducir o aumentar tamaño del útil"),
        ShortcutRow(keys: "⌥ + Arrastrar", label: "Ajustar Tamaño y Agua / Humedad en vivo"),
        ShortcutRow(keys: "Clic derecho", label: "Menú radial rápido bajo el cursor"),
        ShortcutRow(keys: "Doble toque Pencil", label: "Alternar entre útil activo y Pincel de Agua"),
    ]

    private let paletteShortcuts: [ShortcutRow] = [
        ShortcutRow(keys: "P", label: "Mostrar u ocultar la Paleta física y porcelana"),
        ShortcutRow(keys: "W", label: "Vaso de agua · enjuagar el útil (carga 0 %)"),
        ShortcutRow(keys: "I  /  ⌥⌘I", label: "Muestreo físico de receta sobre el soporte"),
        ShortcutRow(keys: "D  /  ⌘D", label: "Secar la capa activa al instante"),
        ShortcutRow(keys: "Arrastrar pastilla", label: "Depositar pigmento directo sobre la porcelana"),
        ShortcutRow(keys: "⌥ + Clic / Clic der.", label: "Muestrear porcelana sin alterar los charcos"),
    ]

    private let navigationShortcuts: [ShortcutRow] = [
        ShortcutRow(keys: "Espacio + Arrastrar", label: "Desplazar el soporte libremente"),
        ShortcutRow(keys: "R + Arrastrar", label: "Rotar el pliego con imán suave a 0°"),
        ShortcutRow(keys: "⌥⌘[  /  ⌥⌘]  /  ⌥⌘0", label: "Rotar ±15° o restablecer rotación 0°"),
        ShortcutRow(keys: "⌘=  /  ⌘−", label: "Acercar o alejar alrededor del pliego"),
        ShortcutRow(keys: "0  /  ⌘0  /  ⌘1", label: "Ajustar a ventana o tamaño real 100 %"),
        ShortcutRow(keys: "F  /  ⇧⌘F", label: "Volteo espejo horizontal"),
        ShortcutRow(keys: "⇧⌘R  /  Tab", label: "Imagen de referencia / Modo enfoque"),
    ]

    private let layerAndFileShortcuts: [ShortcutRow] = [
        ShortcutRow(keys: "⌘Z  /  ⇧⌘Z", label: "Deshacer / Rehacer"),
        ShortcutRow(keys: "⇧⌘N", label: "Nueva capa sobre el soporte compartido"),
        ShortcutRow(keys: "⌘J", label: "Duplicar capa activa"),
        ShortcutRow(keys: "⌘E", label: "Fusionar capa activa hacia abajo"),
        ShortcutRow(keys: "⌘N  /  ⌘O", label: "Nuevo pliego… / Abrir obra .avpp…"),
        ShortcutRow(keys: "⌘S  /  ⇧⌘E", label: "Guardar .avpp / Exportar imagen…"),
        ShortcutRow(keys: "⌘,  /  ⌘/", label: "Preferencias del estudio / Esta guía"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AtelierPalette.ceruleanWet.opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: "paintbrush.pointed.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AtelierPalette.ceruleanWet)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Guía del estudio y atajos")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Gestos bimanuales, porcelana de mezcla y control fluido del soporte.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Listo") {
                    isPresented = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .keyboardShortcut(.cancelAction)
            }

            Divider()

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    shortcutSection(
                        title: "PINCELES Y TRAZO",
                        symbol: "paintbrush.fill",
                        rows: brushShortcuts
                    )
                    shortcutSection(
                        title: "PALETA Y PORCELANA",
                        symbol: "paintpalette.fill",
                        rows: paletteShortcuts
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 14) {
                    shortcutSection(
                        title: "NAVEGACIÓN Y LIENZO",
                        symbol: "hand.draw.fill",
                        rows: navigationShortcuts
                    )
                    shortcutSection(
                        title: "CAPAS Y ARCHIVO",
                        symbol: "square.3.layers.3d",
                        rows: layerAndFileShortcuts
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20)
        .frame(width: 660)
    }

    private func shortcutSection(
        title: String,
        symbol: String,
        rows: [ShortcutRow]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5.5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 5.5) {
                ForEach(rows) { row in
                    HStack(alignment: .center, spacing: 10) {
                        Text(row.label)
                            .font(.system(size: 11))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer(minLength: 6)
                        Text(row.keys)
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.primary.opacity(0.065))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.7)
                            )
                            .fixedSize()
                    }
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.032), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.075), lineWidth: 0.75)
            )
        }
    }
}
