import AVeryPersonalPainterCore
import SwiftUI

/// Compact Layers Popover implementing ADR-0003 & Issue #12:
/// independent wet layers over shared paper support with explicit `Seca` / `Húmeda activa` /
/// `Húmeda en pausa` badges and Kubelka optical glaze intensity (`0–100%`).
struct LayersPopoverView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var focusedRenamingLayerID: UInt64?

    private var activeLayer: LayerItem? {
        guard model.activeLayerIndex >= 0, model.activeLayerIndex < model.layers.count else {
            return model.layers.first
        }
        return model.layers[model.activeLayerIndex]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("CAPAS")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    Text("\(model.layers.count) \(model.layers.count == 1 ? "capa" : "capas") sobre soporte compartido")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                Button {
                    model.addLayer()
                } label: {
                    Label("Nueva", systemImage: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .help("Añadir nueva capa encima de la capa activa")
            }

            // Subtle VRAM/budget advisory per Issue #12
            if model.showsLayerMemoryAdvisory {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text("Tienes \(model.layers.count) capas (\(model.pausedWetLayerCount) húmedas en pausa). Secar capas inactivas libera memoria de fluidos.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            // Top-to-bottom layer stack
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 5) {
                    ForEach(Array(model.layers.reversed())) { layer in
                        layerRow(layer)
                    }
                }
            }
            .frame(maxHeight: 240)

            Divider()

            // Selected layer optical blend mode, intensity & structural controls
            if let current = activeLayer {
                VStack(alignment: .leading, spacing: 9) {
                    activeLayerBlendModeRow(current)

                    AtelierSlider(
                        title: "Intensidad óptica (veladura)",
                        valueText: "\(Int((current.opacity * 100.0).rounded()))%",
                        value: Binding(
                            get: { Double(current.opacity) },
                            set: { model.setLayerOpacity(at: current.index, opacity: Float($0)) }
                        ),
                        range: 0.0...1.0,
                        style: .ink
                    )

                    // Order / duplicate / merge / delete toolbar
                    HStack(spacing: 5) {
                        compactIconButton("arrow.up", help: "Subir capa", disabled: current.index >= model.layers.count - 1) {
                            model.moveLayer(from: current.index, to: current.index + 1)
                        }
                        compactIconButton("arrow.down", help: "Bajar capa", disabled: current.index <= 0) {
                            model.moveLayer(from: current.index, to: current.index - 1)
                        }
                        compactIconButton("plus.square.on.square", help: "Duplicar capa", disabled: false) {
                            model.duplicateLayer(at: current.index)
                        }
                        compactIconButton("square.stack.3d.down.right", help: "Fusionar hacia abajo (seca si está húmeda)", disabled: current.index <= 0) {
                            model.mergeLayerDown(at: current.index)
                        }
                        Spacer()
                        compactIconButton("trash", help: "Eliminar capa", disabled: model.layers.count <= 1, destructive: true) {
                            model.deleteLayer(at: current.index)
                        }
                    }

                    // Physical layer actions
                    HStack(spacing: 6) {
                        physicalActionButton("Secar (D)", symbol: "wind") {
                            model.dryInstantly()
                        }
                        physicalActionButton("Mojar capa", symbol: "humidity.fill") {
                            model.wetEntireSupport()
                        }
                        physicalActionButton("Limpiar", symbol: "doc") {
                            model.clearCanvas()
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 296)
        .onAppear {
            model.refreshLayersFromEngine()
        }
        .onChange(of: model.renamingLayerID) { _, nextID in
            focusedRenamingLayerID = nextID
        }
    }

    private func activeLayerBlendModeRow(_ layer: LayerItem) -> some View {
        let tint = blendModeTint(layer.blendMode)
        return HStack(spacing: 8) {
            Text("Modo óptico")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)

            Spacer()

            Menu {
                ForEach(LayerBlendModeChoice.allCases) { mode in
                    Button {
                        model.setLayerBlendMode(at: layer.index, mode: mode)
                    } label: {
                        if layer.blendMode == mode {
                            Label(mode.label, systemImage: "checkmark")
                        } else {
                            Text(mode.label)
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: blendModeSymbol(layer.blendMode))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(layer.blendMode == .normal ? .secondary : tint)
                    Text(layer.blendMode.label)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(layer.blendMode == .normal ? .primary : tint)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8.5)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(
                            layer.blendMode == .normal
                                ? Color.primary.opacity(0.055)
                                : tint.opacity(colorScheme == .dark ? 0.20 : 0.12)
                        )
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            layer.blendMode == .normal
                                ? Color.primary.opacity(0.10)
                                : tint.opacity(colorScheme == .dark ? 0.50 : 0.36),
                            lineWidth: 0.75
                        )
                )
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Modo de fusión óptica Kubelka-Munk para la capa activa")
        }
    }

    private func layerRow(_ layer: LayerItem) -> some View {
        let isActive = layer.index == model.activeLayerIndex
        return HStack(spacing: 7) {
            // Visibility eye
            Button {
                model.setLayerVisibility(at: layer.index, visible: !layer.visible)
            } label: {
                Image(systemName: layer.visible ? "eye" : "eye.slash")
                    .font(.system(size: 11))
                    .foregroundStyle(layer.visible ? .primary : .tertiary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help(layer.visible ? "Ocultar capa" : "Mostrar capa")

            // Layer name + badges
            VStack(alignment: .leading, spacing: 2.5) {
                if model.renamingLayerID == layer.id {
                    TextField("Nombre de capa", text: $model.layerRenameDraft)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.mini)
                        .focused($focusedRenamingLayerID, equals: layer.id)
                        .onSubmit {
                            model.renameLayer(at: layer.index, name: model.layerRenameDraft)
                            model.renamingLayerID = nil
                        }
                        .onExitCommand {
                            model.renamingLayerID = nil
                        }
                } else {
                    HStack(spacing: 5) {
                        Text(layer.name)
                            .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
                            .foregroundStyle(layer.visible ? .primary : .secondary)
                            .lineLimit(1)
                            .onTapGesture(count: 2) {
                                model.layerRenameDraft = layer.name
                                model.renamingLayerID = layer.id
                            }

                        if layer.hasGraphite {
                            Image(systemName: "pencil")
                                .font(.system(size: 8.5))
                                .foregroundStyle(.secondary)
                                .help("Contiene grafito seco")
                        }
                    }
                }

                HStack(spacing: 5) {
                    wetStateBadge(layer.wetStatus)
                    if layer.blendMode != .normal {
                        blendModeRowBadge(layer)
                    }
                    Text("\(Int((layer.opacity * 100).rounded()))%")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 4)

            // Rename trigger
            Button {
                if model.renamingLayerID == layer.id {
                    model.renameLayer(at: layer.index, name: model.layerRenameDraft)
                    model.renamingLayerID = nil
                } else {
                    model.layerRenameDraft = layer.name
                    model.renamingLayerID = layer.id
                }
            } label: {
                Image(systemName: model.renamingLayerID == layer.id ? "checkmark" : "pencil")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .help("Renombrar capa")

            // Lock toggle
            Button {
                model.setLayerLocked(at: layer.index, locked: !layer.locked)
            } label: {
                Image(systemName: layer.locked ? "lock.fill" : "lock.open")
                    .font(.system(size: 10.5))
                    .foregroundStyle(layer.locked ? Color.orange : Color.secondary.opacity(0.6))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help(layer.locked ? "Desbloquear capa" : "Bloquear capa")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6.5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isActive ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isActive ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.07),
                    lineWidth: isActive ? 1.0 : 0.7
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if model.renamingLayerID != layer.id {
                model.selectLayer(at: layer.index)
            }
        }
        .contextMenu {
            Menu("Modo óptico") {
                ForEach(LayerBlendModeChoice.allCases) { mode in
                    Button {
                        model.setLayerBlendMode(at: layer.index, mode: mode)
                    } label: {
                        if layer.blendMode == mode {
                            Label(mode.label, systemImage: "checkmark")
                        } else {
                            Text(mode.label)
                        }
                    }
                }
            }
            Divider()
            Button("Renombrar capa") {
                model.layerRenameDraft = layer.name
                model.renamingLayerID = layer.id
            }
        }
    }

    private func blendModeRowBadge(_ layer: LayerItem) -> some View {
        let tint = blendModeTint(layer.blendMode)
        return Menu {
            ForEach(LayerBlendModeChoice.allCases) { mode in
                Button {
                    model.setLayerBlendMode(at: layer.index, mode: mode)
                } label: {
                    if layer.blendMode == mode {
                        Label(mode.label, systemImage: "checkmark")
                    } else {
                        Text(mode.label)
                    }
                }
            }
        } label: {
            Text(layer.blendMode.shortLabel)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 1.5)
                .background(tint.opacity(colorScheme == .dark ? 0.22 : 0.13), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(tint.opacity(colorScheme == .dark ? 0.45 : 0.30), lineWidth: 0.65)
                )
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Modo óptico: \(layer.blendMode.label) · clic para cambiar")
    }

    private func blendModeTint(_ mode: LayerBlendModeChoice) -> Color {
        switch mode {
        case .normal:
            Color.secondary
        case .multiplyGlaze:
            colorScheme == .dark
                ? Color(.displayP3, red: 0.72, green: 0.58, blue: 0.98, opacity: 1.0)
                : Color(.displayP3, red: 0.42, green: 0.24, blue: 0.74, opacity: 1.0)
        case .screenLight:
            colorScheme == .dark
                ? Color(.displayP3, red: 0.98, green: 0.76, blue: 0.30, opacity: 1.0)
                : Color(.displayP3, red: 0.72, green: 0.46, blue: 0.06, opacity: 1.0)
        }
    }

    private func blendModeSymbol(_ mode: LayerBlendModeChoice) -> String {
        switch mode {
        case .normal: "square.2.layers.3d"
        case .multiplyGlaze: "drop.halffull"
        case .screenLight: "sun.max"
        }
    }

    private func wetStateBadge(_ status: WetStatus) -> some View {
        let tint: Color = switch status {
        case .dry:
            Color.secondary
        case .wetActive:
            Color(.displayP3, red: 0.16, green: 0.58, blue: 0.88, opacity: 1.0)
        case .wetPaused:
            Color(.displayP3, red: 0.85, green: 0.56, blue: 0.14, opacity: 1.0)
        }
        return HStack(spacing: 3.5) {
            Circle()
                .fill(tint)
                .frame(width: 5.5, height: 5.5)
            Text(status.layerBadgeLabel)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(status == .dry ? .secondary : tint)
        }
        .padding(.horizontal, 5.5)
        .padding(.vertical, 1.5)
        .background(tint.opacity(0.12), in: Capsule())
    }

    private func compactIconButton(
        _ systemImage: String,
        help: String,
        disabled: Bool,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 28, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )
                .foregroundStyle(disabled ? Color.secondary.opacity(0.35) : (destructive ? Color.red.opacity(0.85) : Color.primary))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    private func physicalActionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5.5)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7)
            )
        }
        .buttonStyle(.plain)
    }
}
