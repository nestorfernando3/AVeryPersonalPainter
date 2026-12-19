import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Compact Liquid Glass Layers Popover implementing ADR-0003 & Issue #12:
/// independent wet layers over shared paper support with explicit `Seca` / `Húmeda activa` /
/// `Húmeda en pausa` badges and Kubelka optical glaze intensity (`0–100%`).
struct LayersPopoverView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @FocusState private var focusedRenamingLayerID: UInt64?

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
    }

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
                    Text(StudioL10n.string("CAPAS"))
                        .font(LiquidGlassTokens.Typography.sectionHeader)
                        .tracking(0.8)
                        .foregroundStyle(colorScheme == .dark ? Color.primary.opacity(0.76) : Color.secondary)
                    Text(
                        model.layers.count == 1
                            ? StudioL10n.string("1 capa sobre soporte compartido")
                            : StudioL10n.string("\(model.layers.count) capas sobre soporte compartido")
                    )
                    .font(LiquidGlassTokens.Typography.caption)
                    .foregroundStyle(colorScheme == .dark ? Color.primary.opacity(0.76) : Color.secondary)
                }

                Spacer()

                LayerNewPillButton(accent: accentForeground) {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    model.addLayer()
                }
                .help(StudioL10n.string("Añadir nueva capa encima de la capa activa"))
            }

            // Subtle VRAM/budget advisory per Issue #12
            if model.showsLayerMemoryAdvisory {
                let advisoryAmber = LiquidGlassTokens.Palette.warningAmber(for: colorScheme, contrast: colorSchemeContrast)
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "info.circle")
                        .font(LiquidGlassTokens.Typography.iconSmall)
                        .foregroundStyle(advisoryAmber)
                    Text(
                        StudioL10n.string(
                            "Tienes \(model.layers.count) capas (\(model.pausedWetLayerCount) húmedas en pausa). Secar capas inactivas libera memoria de fluidos."
                        )
                    )
                    .font(LiquidGlassTokens.Typography.caption)
                    .foregroundStyle(colorScheme == .dark ? Color.primary.opacity(0.78) : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8.5)
                .liquidGlassCard(cornerRadius: 10, isSelected: true, accent: advisoryAmber)
            }

            // Top-to-bottom layer stack
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 5.5) {
                    ForEach(Array(model.layers.reversed())) { layer in
                        layerRow(layer)
                    }
                }
            }
            .frame(maxHeight: 240)

            LiquidGlassDivider(.horizontal)

            // Selected layer optical blend mode, intensity & structural controls
            if let current = activeLayer {
                VStack(alignment: .leading, spacing: 9) {
                    activeLayerBlendModeRow(current)

                    AtelierSlider(
                        title: StudioL10n.string("Intensidad óptica (veladura)"),
                        valueText: "\(Int((current.opacity * 100.0).rounded()))%",
                        value: Binding(
                            get: { Double(current.opacity) },
                            set: { model.setLayerOpacity(at: current.index, opacity: Float($0)) }
                        ),
                        range: 0.0...1.0,
                        style: .ink
                    )

                    // Order / duplicate / merge / delete toolbar
                    HStack(spacing: 5.5) {
                        compactIconButton("arrow.up", help: StudioL10n.string("Subir capa"), disabled: current.index >= model.layers.count - 1) {
                            model.moveLayer(from: current.index, to: current.index + 1)
                        }
                        compactIconButton("arrow.down", help: StudioL10n.string("Bajar capa"), disabled: current.index <= 0) {
                            model.moveLayer(from: current.index, to: current.index - 1)
                        }
                        compactIconButton("plus.square.on.square", help: StudioL10n.string("Duplicar capa"), disabled: false) {
                            model.duplicateLayer(at: current.index)
                        }
                        compactIconButton("square.stack.3d.down.right", help: StudioL10n.string("Fusionar hacia abajo (seca si está húmeda)"), disabled: current.index <= 0) {
                            model.mergeLayerDown(at: current.index)
                        }
                        Spacer()
                        compactIconButton("trash", help: StudioL10n.string("Eliminar capa"), disabled: model.layers.count <= 1, destructive: true) {
                            model.deleteLayer(at: current.index)
                        }
                    }

                    // Physical layer actions
                    HStack(spacing: 6) {
                        physicalActionButton(StudioL10n.string("Secar (D)"), symbol: "wind") {
                            model.dryInstantly()
                        }
                        physicalActionButton(
                            StudioL10n.string("Mojar capa"),
                            symbol: "humidity.fill",
                            iconTint: LiquidGlassTokens.Palette.wetActive(for: colorScheme, contrast: colorSchemeContrast)
                        ) {
                            model.wetEntireSupport()
                        }
                        physicalActionButton(StudioL10n.string("Limpiar"), symbol: "doc") {
                            model.clearCanvas()
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 298)
        .liquidGlassPopoverSurface()
        .onAppear {
            model.refreshLayersFromEngine()
        }
        .onChange(of: model.renamingLayerID) { _, nextID in
            focusedRenamingLayerID = nextID
        }
    }

    private func activeLayerBlendModeRow(_ layer: LayerItem) -> some View {
        let tint = blendModeTint(layer.blendMode)
        let isCustomMode = layer.blendMode != .normal
        return HStack(spacing: 8) {
            Text(StudioL10n.string("Modo óptico"))
                .font(LiquidGlassTokens.Typography.compactMedium)
                .foregroundStyle(colorScheme == .dark ? Color.primary.opacity(0.78) : Color.secondary)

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
                        .font(LiquidGlassTokens.Typography.iconMicro)
                        .foregroundStyle(
                            isCustomMode
                                ? tint
                                : (colorScheme == .dark ? Color.primary.opacity(0.78) : Color.secondary)
                        )
                    Text(layer.blendMode.label)
                        .font(LiquidGlassTokens.Typography.compactSemibold)
                        .foregroundStyle(isCustomMode ? tint : .primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(LiquidGlassTokens.Typography.nano)
                        .foregroundStyle(colorScheme == .dark ? Color.primary.opacity(0.76) : Color.secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(
                    Capsule()
                        .fill(
                            LiquidGlassTokens.innerCardFill(
                                for: colorScheme,
                                isSelected: isCustomMode,
                                accent: tint
                            )
                        )
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LiquidGlassTokens.bezelRim(
                                for: colorScheme,
                                accent: tint,
                                isSelected: isCustomMode
                            ),
                            lineWidth: isCustomMode ? 0.95 : 0.7
                        )
                )
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
            .menuIndicator(.hidden)
            .fixedSize()
            .help(StudioL10n.string("Modo de fusión óptica Kubelka-Munk para la capa activa"))
        }
    }

    private func layerRow(_ layer: LayerItem) -> some View {
        let isActive = layer.index == model.activeLayerIndex
        let rowSecondary: Color = colorScheme == .dark
            ? Color.primary.opacity(isActive ? 0.82 : 0.76)
            : Color.secondary
        let lockedTint = LiquidGlassTokens.Palette.warningAmber(for: colorScheme, contrast: colorSchemeContrast)
        let unlockedTint: Color = colorScheme == .dark
            ? Color.primary.opacity(isActive ? 0.80 : 0.76)
            : Color.secondary.opacity(0.65)
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        let opacityPct = Int((layer.opacity * 100).rounded())

        return HStack(spacing: 7) {
            // Visibility eye
            Button {
                model.setLayerVisibility(at: layer.index, visible: !layer.visible)
            } label: {
                Image(systemName: layer.visible ? "eye" : "eye.slash")
                    .font(LiquidGlassTokens.Typography.iconSmall)
                    .foregroundStyle(
                        layer.visible
                            ? Color.primary
                            : (colorScheme == .dark ? Color.primary.opacity(0.60) : Color.secondary.opacity(0.55))
                    )
                    .frame(width: 20, height: 20)
                    .atelierHitTarget()
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.90))
            .help(layer.visible ? StudioL10n.string("Ocultar capa") : StudioL10n.string("Mostrar capa"))
            .accessibilityLabel(
                layer.visible
                    ? StudioL10n.string("Ocultar capa \(layer.name)")
                    : StudioL10n.string("Mostrar capa \(layer.name)")
            )

            // Layer name + badges
            VStack(alignment: .leading, spacing: 2.5) {
                if model.renamingLayerID == layer.id {
                    TextField(StudioL10n.string("Nombre de capa"), text: $model.layerRenameDraft)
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
                            .font(isActive ? LiquidGlassTokens.Typography.bodySemibold : LiquidGlassTokens.Typography.body)
                            .foregroundStyle(layer.visible ? Color.primary : rowSecondary)
                            .lineLimit(1)
                            .onTapGesture(count: 2) {
                                model.layerRenameDraft = layer.name
                                model.renamingLayerID = layer.id
                            }

                        if layer.hasGraphite {
                            Image(systemName: "pencil")
                                .font(LiquidGlassTokens.Typography.nano)
                                .foregroundStyle(rowSecondary)
                                .help(StudioL10n.string("Contiene grafito seco"))
                        }

                        if layer.hasMask {
                            Image(systemName: "drop.halffull")
                                .font(LiquidGlassTokens.Typography.nano)
                                .foregroundStyle(LiquidGlassTokens.Palette.studioGold(for: colorScheme, contrast: colorSchemeContrast))
                                .help(StudioL10n.string("Contiene reserva de enmascarado"))
                        }
                    }
                }

                HStack(spacing: 5) {
                    wetStateBadge(layer.wetStatus, isActiveRow: isActive)
                    if layer.blendMode != .normal {
                        blendModeRowBadge(layer)
                    }
                    Text(verbatim: "\(opacityPct)%")
                        .font(LiquidGlassTokens.Typography.monoMicro)
                        .monospacedDigit()
                        .foregroundStyle(rowSecondary)
                }
            }
            .accessibilityElement(children: model.renamingLayerID == layer.id ? .contain : .combine)
            .accessibilityLabel(layerRowAccessibilityLabel(layer, opacityPct: opacityPct))
            .accessibilityAddTraits(
                model.renamingLayerID == layer.id
                    ? []
                    : (isActive ? [.isButton, .isSelected] : .isButton)
            )
            .accessibilityAction {
                if model.renamingLayerID != layer.id {
                    model.selectLayer(at: layer.index)
                }
            }
            .accessibilityAction(named: Text(StudioL10n.string("Renombrar capa"))) {
                model.layerRenameDraft = layer.name
                model.renamingLayerID = layer.id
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
                    .font(LiquidGlassTokens.Typography.caption)
                    .foregroundStyle(model.renamingLayerID == layer.id ? accentFg : rowSecondary)
                    .frame(width: 18, height: 18)
                    .atelierHitTarget()
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.90))
            .help(StudioL10n.string("Renombrar capa"))
            .accessibilityLabel(
                model.renamingLayerID == layer.id
                    ? StudioL10n.string("Confirmar nuevo nombre de capa \(layer.name)")
                    : StudioL10n.string("Renombrar capa \(layer.name)")
            )

            // Lock toggle
            Button {
                model.setLayerLocked(at: layer.index, locked: !layer.locked)
            } label: {
                Image(systemName: layer.locked ? "lock.fill" : "lock.open")
                    .font(LiquidGlassTokens.Typography.compactMedium)
                    .foregroundStyle(layer.locked ? lockedTint : unlockedTint)
                    .frame(width: 20, height: 20)
                    .atelierHitTarget()
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.90))
            .help(layer.locked ? StudioL10n.string("Desbloquear capa") : StudioL10n.string("Bloquear capa"))
            .accessibilityLabel(
                layer.locked
                    ? StudioL10n.string("Desbloquear capa \(layer.name)")
                    : StudioL10n.string("Bloquear capa \(layer.name)")
            )
        }
        .padding(.horizontal, 8.5)
        .padding(.vertical, 6.5)
        .modifier(LayerRowGlassModifier(isActive: isActive, accent: accentFg))
        .contentShape(Rectangle())
        .onTapGesture {
            if model.renamingLayerID != layer.id {
                model.selectLayer(at: layer.index)
            }
        }
        .contextMenu {
            Menu(StudioL10n.string("Modo óptico")) {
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
            Button(StudioL10n.string("Renombrar capa")) {
                model.layerRenameDraft = layer.name
                model.renamingLayerID = layer.id
            }
        }
    }

    private func layerRowAccessibilityLabel(_ layer: LayerItem, opacityPct: Int) -> String {
        var parts = [
            StudioL10n.string("Capa \(layer.name), \(layer.wetStatus.layerBadgeLabel), opacidad \(opacityPct)%")
        ]
        if layer.hasGraphite {
            parts.append(StudioL10n.string("con grafito"))
        }
        if layer.hasMask {
            parts.append(StudioL10n.string("con reserva"))
        }
        return parts.joined(separator: ", ")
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
                .font(LiquidGlassTokens.Typography.nano)
                .foregroundStyle(tint)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 1.5)
                .background(tint.opacity(colorScheme == .dark ? 0.24 : 0.14), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(tint.opacity(colorScheme == .dark ? 0.48 : 0.34), lineWidth: 0.65)
                )
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(StudioL10n.string("Modo óptico: \(layer.blendMode.label) · clic para cambiar"))
    }

    private func blendModeTint(_ mode: LayerBlendModeChoice) -> Color {
        switch mode {
        case .normal:
            Color.secondary
        case .multiplyGlaze:
            LiquidGlassTokens.color(.glaze, for: colorScheme)
        case .screenLight:
            LiquidGlassTokens.Palette.warningAmber(for: colorScheme, contrast: colorSchemeContrast)
        }
    }

    private func blendModeSymbol(_ mode: LayerBlendModeChoice) -> String {
        switch mode {
        case .normal: "square.2.layers.3d"
        case .multiplyGlaze: "drop.halffull"
        case .screenLight: "sun.max"
        }
    }

    private func wetStateBadge(_ status: WetStatus, isActiveRow: Bool = false) -> some View {
        let dryTint: Color = colorScheme == .dark
            ? Color.primary.opacity(isActiveRow ? 0.80 : 0.76)
            : Color.secondary
        let tint: Color = switch status {
        case .dry:
            dryTint
        case .wetActive:
            LiquidGlassTokens.Palette.wetActive(for: colorScheme, contrast: colorSchemeContrast)
        case .wetPaused:
            LiquidGlassTokens.Palette.warningAmber(for: colorScheme, contrast: colorSchemeContrast)
        }
        return HStack(spacing: 3.5) {
            Circle()
                .fill(tint)
                .frame(width: 5.5, height: 5.5)
            Text(status.layerBadgeLabel)
                .font(colorScheme == .dark ? LiquidGlassTokens.Typography.tinySemibold : LiquidGlassTokens.Typography.tiny)
                .foregroundStyle(status == .dry ? dryTint : tint)
        }
        .padding(.horizontal, 5.5)
        .padding(.vertical, 1.5)
        .background(tint.opacity(colorScheme == .dark ? 0.22 : 0.12), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(
                    tint.opacity(colorScheme == .dark && status != .dry ? 0.38 : 0.0),
                    lineWidth: 0.6
                )
        )
    }

    private func compactIconButton(
        _ systemImage: String,
        help: String,
        disabled: Bool,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        LayerCompactIconButton(
            systemImage: systemImage,
            helpText: help,
            disabled: disabled,
            destructive: destructive,
            accent: accentForeground,
            action: action
        )
    }

    private func physicalActionButton(
        _ title: String,
        symbol: String,
        iconTint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        LayerPhysicalActionButton(
            title: title,
            symbol: symbol,
            iconTint: iconTint,
            accent: accentForeground,
            action: action
        )
    }
}

// MARK: - Sculpted Liquid Glass Layer Row & Hover-Polished Controls

fileprivate struct LayerRowGlassModifier: ViewModifier {
    let isActive: Bool
    let accent: Color

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    fileprivate var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let dark = colorScheme == .dark

        content
            .liquidGlassCard(cornerRadius: 11, isSelected: isActive, accent: accent)
            .overlay(
                // Sculpted upper specular sheen on active row & crisp hover lift on inactive rows
                ZStack(alignment: .leading) {
                    if isActive {
                        shape
                            .inset(by: 0.8)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(dark ? 0.16 : 0.44),
                                        accent.opacity(dark ? 0.08 : 0.04),
                                        Color.clear,
                                    ],
                                    startPoint: .top,
                                    endPoint: UnitPoint(x: 0.5, y: 0.58)
                                )
                            )

                        Capsule(style: .continuous)
                            .fill(accent)
                            .frame(width: 2.5, height: 22)
                            .shadow(color: accent.opacity(dark ? 0.72 : 0.45), radius: 3.5, x: 0.5)
                            .padding(.leading, 3.2)
                    } else if isHovered {
                        shape
                            .fill(Color.white.opacity(dark ? 0.065 : 0.30))
                        shape
                            .strokeBorder(
                                Color.white.opacity(dark ? 0.24 : 0.78),
                                lineWidth: 0.85
                            )
                    }
                }
                .allowsHitTesting(false)
            )
            .onHover { hovering in
                if reduceMotion {
                    isHovered = hovering
                } else {
                    withAnimation(LiquidGlassMotion.hoverEase) {
                        isHovered = hovering
                    }
                }
            }
    }
}

fileprivate struct LayerNewPillButton: View {
    let accent: Color
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    fileprivate var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    var body: some View {
        let dark = colorScheme == .dark
        Button(action: action) {
            Label(StudioL10n.string("Nueva"), systemImage: "plus")
                .font(LiquidGlassTokens.Typography.labelSemibold)
                .padding(.horizontal, 9.5)
                .padding(.vertical, 4.5)
                .background(
                    ZStack {
                        Capsule()
                            .fill(
                                LiquidGlassTokens.innerCardFill(
                                    for: colorScheme,
                                    isSelected: true,
                                    accent: accent
                                )
                            )
                        if isHovered {
                            Capsule()
                                .fill(accent.opacity(dark ? 0.14 : 0.10))
                        }
                    }
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LiquidGlassTokens.bezelRim(for: colorScheme, accent: accent, isSelected: true),
                            lineWidth: isHovered ? 1.05 : 0.85
                        )
                )
                .foregroundStyle(accent)
                .shadow(
                    color: accent.opacity(isHovered ? (dark ? 0.34 : 0.22) : (dark ? 0.16 : 0.10)),
                    radius: isHovered ? 5 : 2.5,
                    y: 1
                )
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.94))
        .accessibilityLabel(StudioL10n.string("Añadir nueva capa"))
        .onHover { hovering in
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(LiquidGlassMotion.hoverEase) {
                    isHovered = hovering
                }
            }
        }
    }
}

fileprivate struct LayerCompactIconButton: View {
    let systemImage: String
    let helpText: String
    let disabled: Bool
    let destructive: Bool
    let accent: Color
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    fileprivate var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    var body: some View {
        let dark = colorScheme == .dark
        let destructiveTint = LiquidGlassTokens.Palette.destructive(for: colorScheme, contrast: colorSchemeContrast)
        let activeHover = isHovered && !disabled
        let hoverAccent = destructive ? destructiveTint : accent
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        Button(action: action) {
            Image(systemName: systemImage)
                .font(LiquidGlassTokens.Typography.iconSmall)
                .frame(width: 28, height: 25)
                .liquidGlassCard(cornerRadius: 8, isSelected: activeHover && destructive, accent: hoverAccent)
                .overlay(
                    Group {
                        if activeHover {
                            shape
                                .fill(hoverAccent.opacity(dark ? 0.12 : 0.08))
                            shape
                                .strokeBorder(
                                    hoverAccent.opacity(dark ? 0.56 : 0.42),
                                    lineWidth: 0.9
                                )
                        }
                    }
                    .allowsHitTesting(false)
                )
                .foregroundStyle(
                    disabled
                        ? (dark ? Color.primary.opacity(0.42) : Color.secondary.opacity(0.35))
                        : (destructive ? destructiveTint : (activeHover ? hoverAccent : (dark ? Color.primary.opacity(0.88) : Color.primary)))
                )
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
        .disabled(disabled)
        .onHover { hovering in
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(LiquidGlassMotion.hoverEase) {
                    isHovered = hovering
                }
            }
        }
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

fileprivate struct LayerPhysicalActionButton: View {
    let title: String
    let symbol: String
    let iconTint: Color?
    let accent: Color
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    fileprivate var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    var body: some View {
        let dark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let hoverAccent = iconTint ?? accent

        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(LiquidGlassTokens.Typography.captionMedium)
                    .foregroundStyle(
                        iconTint ?? (isHovered ? accent : (dark ? Color.primary.opacity(0.84) : Color.secondary))
                    )
                Text(title)
                    .font(LiquidGlassTokens.Typography.captionMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .liquidGlassCard(cornerRadius: 9, isSelected: false, accent: hoverAccent)
            .overlay(
                Group {
                    if isHovered {
                        shape
                            .fill(Color.white.opacity(dark ? 0.08 : 0.34))
                        shape
                            .strokeBorder(
                                hoverAccent.opacity(dark ? 0.50 : 0.38),
                                lineWidth: 0.85
                            )
                    }
                }
                .allowsHitTesting(false)
            )
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
        .onHover { hovering in
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(LiquidGlassMotion.hoverEase) {
                    isHovered = hovering
                }
            }
        }
    }
}
