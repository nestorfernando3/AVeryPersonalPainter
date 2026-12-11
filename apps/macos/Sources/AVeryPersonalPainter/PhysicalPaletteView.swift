import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Museum-grade ergonomic horizontal floating Liquid Glass Porcelain Godete (`676 pt` wide) that
/// hugs its content vertically with zero dead space while preserving 100 % Display P3 color fidelity
/// on every pigment half-pan, the `672×672` porcelain mixing tray, and all 8 ceramic mini-wells:
/// - Left Column (`276 pt`): Curated Estuche de pigmentos (Clásico / Paisaje / Botánico) with
///   traveling glass lens tabs, draggable sculpted porcelain pans, Active Recipe Card, and crystal
///   glass Vaso de agua (`W`).
/// - Right Column (`356 pt`): Mesa de Mezcla de Porcelana with 4 tactile traveling-lens mixing
///   modes, untouched 1:1 SQUARE `336×336 pt` Retina (`672×672`) ceramic surface, and the 8
///   glazed-ceramic Saved Mixture mini-wells strip directly underneath.
struct PhysicalPaletteView: View {
    @Bindable var model: StudioModel
    var maxAvailableHeight: CGFloat = 760
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isRenameFieldFocused: Bool

    private var panColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 6), count: 5)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            paletteContent
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.vertical, showsIndicators: false) {
                paletteContent
            }
            .frame(width: 676, height: maxAvailableHeight)
        }
        .liquidGlassPanel(cornerRadius: 24, tone: .regular, interactive: false, shadowRadius: 28, shadowY: 12)
        .onAppear {
            model.refreshMixingTrayImage()
        }
        .onChange(of: model.renamingSavedMixtureIndex) { _, nextIndex in
            isRenameFieldFocused = (nextIndex != nil)
        }
    }

    private var paletteContent: some View {
        VStack(alignment: .leading, spacing: 11) {
            headerBar

            LiquidGlassDivider(.horizontal)

            HStack(alignment: .top, spacing: 14) {
                leftPigmentColumn
                    .frame(width: 276)

                LiquidGlassDivider(.vertical(height: nil))

                rightPorcelainColumn
                    .frame(width: 356)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 676)
    }

    // MARK: - Top Header

    private var terracottaForeground: Color {
        colorScheme == .dark
            ? Color(.displayP3, red: 1.0, green: 0.64, blue: 0.48, opacity: 1.0)
            : AtelierPalette.warmTerracotta
    }

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "paintpalette.fill")
                    .font(LiquidGlassTokens.Typography.labelSemibold)
                    .foregroundStyle(terracottaForeground)
                Text(StudioL10n.string("PALETA FÍSICA · GODETE DE PORCELANA"))
                    .font(LiquidGlassTokens.Typography.sectionHeader)
                    .tracking(0.85)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.isPalettePinned.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: model.isPalettePinned ? "pin.fill" : "pin")
                        .font(LiquidGlassTokens.Typography.captionSemibold)
                    Text(model.isPalettePinned ? StudioL10n.string("Fijada") : StudioL10n.string("Fijar"))
                        .font(LiquidGlassTokens.Typography.captionMedium)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(
                            LiquidGlassTokens.innerCardFill(
                                for: colorScheme,
                                isSelected: model.isPalettePinned,
                                accent: accentForeground
                            )
                        )
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LiquidGlassTokens.bezelRim(
                                for: colorScheme,
                                accent: accentForeground,
                                isSelected: model.isPalettePinned
                            ),
                            lineWidth: model.isPalettePinned ? 0.95 : 0.7
                        )
                )
                .foregroundStyle(model.isPalettePinned ? accentForeground : .secondary)
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.94))
            .help(StudioL10n.string("Mantener la paleta abierta al tocar el soporte"))
            .accessibilityLabel(
                model.isPalettePinned
                    ? StudioL10n.string("Desfijar paleta física")
                    : StudioL10n.string("Fijar paleta física")
            )
            .accessibilityAddTraits(model.isPalettePinned ? .isSelected : [])

            Button {
                model.togglePalette()
            } label: {
                Image(systemName: "xmark")
                    .font(LiquidGlassTokens.Typography.captionSemibold)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(LiquidGlassTokens.innerCardFill(for: colorScheme))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(LiquidGlassTokens.bezelRim(for: colorScheme), lineWidth: 0.7)
                    )
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
            .help(StudioL10n.string("Cerrar paleta física (P)"))
            .accessibilityLabel(StudioL10n.string("Cerrar paleta física"))
        }
    }

    // MARK: - Left Column (276 pt): Estuche de Pigmentos + Active Recipe + Crystal Vaso de Agua

    private var leftPigmentColumn: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Estuche header + discreet "Armonía limitada" toggle + traveling glass lens set selector
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(StudioL10n.string("Estuche de pigmentos"))
                        .font(LiquidGlassTokens.Typography.bodySemibold)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    limitedHarmonyTogglePill
                }

                LiquidGlassSegmentedControl(
                    options: Array(PigmentSetChoice.allCases),
                    selection: $model.selectedPigmentSet,
                    cornerRadius: 8.5,
                    padding: 3,
                    spacing: 3
                ) { set, selected in
                    Text(set.shortLabel)
                        .font(selected ? LiquidGlassTokens.Typography.compactSemibold : LiquidGlassTokens.Typography.compactMedium)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .padding(.vertical, 5)
                        .lineLimit(1)
                }
            }

            // Sculpted porcelain half-pan grid (100 % pure Display P3 pigment swatches, draggable to porcelain)
            let visiblePigments = model.visibleFactoryPigments()
            let activeDominant = model.activeRecipe.isCleanWater ? nil : model.activeRecipe.dominantSlot

            LazyVGrid(columns: panColumns, spacing: 7) {
                ForEach(visiblePigments) { pigment in
                    porcelainPanWell(
                        pigment: pigment,
                        isSelected: activeDominant == pigment.id && model.activeRecipe.topComponents.count <= 1
                    )
                }

                // Custom slots 14 & 15 (if defined)
                ForEach([14, 15], id: \.self) { slot in
                    if let custom = model.customPigments[slot] {
                        porcelainPanWell(
                            pigment: custom,
                            isSelected: activeDominant == slot && model.activeRecipe.topComponents.count <= 1
                        )
                    }
                }

                // Discreet `+` custom pigment studio button
                Button {
                    model.isCustomPigmentPopoverOpen.toggle()
                } label: {
                    VStack(spacing: 3) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .fill(LiquidGlassTokens.innerCardFill(for: colorScheme))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                        .strokeBorder(
                                            style: StrokeStyle(lineWidth: 0.9, dash: [3, 2.5])
                                        )
                                        .foregroundStyle(Color.primary.opacity(0.24))
                                )
                                .frame(height: 38)

                            Image(systemName: "plus")
                                .font(LiquidGlassTokens.Typography.iconStandard)
                                .foregroundStyle(.secondary)
                        }

                        Text(StudioL10n.string("Tono +"))
                            .font(LiquidGlassTokens.Typography.nano)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.94))
                .help(StudioL10n.string("Añadir pigmento personalizado al estuche (espacios 15–16)"))
                .popover(isPresented: $model.isCustomPigmentPopoverOpen, arrowEdge: .trailing) {
                    CustomPigmentCreatorView(model: model)
                }
            }

            // Active Recipe Summary Card + 1-click deposit into porcelain well
            activeRecipeSummaryCard

            // Crystal glass Vaso de agua (W)
            waterJarCard
        }
    }

    private var limitedHarmonyTogglePill: some View {
        let enabled = model.isLimitedHarmonyEnabled
        let activeTint: Color = colorScheme == .dark
            ? Color(.displayP3, red: 0.96, green: 0.72, blue: 0.30, opacity: 1.0)
            : AtelierPalette.warmTerracotta

        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            if reduceMotion {
                model.setLimitedHarmonyEnabled(!enabled)
            } else {
                withAnimation(.easeInOut(duration: 0.20)) {
                    model.setLimitedHarmonyEnabled(!enabled)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: enabled ? "circle.hexagongrid.fill" : "circle.hexagongrid")
                    .font(LiquidGlassTokens.Typography.tinySemibold)
                Text(StudioL10n.string("Armonía"))
                    .font(enabled ? LiquidGlassTokens.Typography.microSemibold : LiquidGlassTokens.Typography.microMedium)
            }
            .foregroundStyle(enabled ? activeTint : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                Capsule()
                    .fill(
                        LiquidGlassTokens.innerCardFill(
                            for: colorScheme,
                            isSelected: enabled,
                            accent: activeTint
                        )
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        LiquidGlassTokens.bezelRim(
                            for: colorScheme,
                            accent: activeTint,
                            isSelected: enabled
                        ),
                        lineWidth: enabled ? 0.95 : 0.7
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.94))
        .help(StudioL10n.string("Armonía limitada: resalta la tríada armónica del estuche sin bloquear ningún pigmento"))
    }

    /// Sculpted porcelain half-pan — Display P3 pigment cake remains 100 % pure and un-tinted.
    private func porcelainPanWell(pigment: PigmentMetadata, isSelected: Bool) -> some View {
        let harmonyEnabled = model.isLimitedHarmonyEnabled
        let inHarmony = model.isPigmentInActiveHarmony(slot: pigment.id)
        let isDimmedByHarmony = harmonyEnabled && !inHarmony
        let showsHarmonyRing = harmonyEnabled && inHarmony && !isSelected
        let harmonyRingColor: Color = colorScheme == .dark
            ? Color(.displayP3, red: 0.96, green: 0.74, blue: 0.34, opacity: 0.72)
            : AtelierPalette.amberUnsaved.opacity(0.72)

        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.selectPigmentWell(slot: pigment.id)
        } label: {
            VStack(spacing: 3) {
                ZStack(alignment: .topTrailing) {
                    // Glazed ceramic half-pan rim
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.white.opacity(0.14), Color.black.opacity(0.28)]
                                    : [AtelierPalette.porcelainLight, Color(.displayP3, red: 0.88, green: 0.86, blue: 0.83, opacity: 1.0)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.black.opacity(colorScheme == .dark ? 0.35 : 0.11), lineWidth: 0.75)
                        )
                        .frame(height: 38)

                    // Pure Display P3 recessed pigment cake (NEVER distorted or tinted by glass)
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(
                            RadialGradient(
                                colors: [
                                    pigment.swatchHighlight,
                                    pigment.swatchColor,
                                    pigment.swatchDeep,
                                ],
                                center: UnitPoint(x: 0.34, y: 0.28),
                                startRadius: 1.5,
                                endRadius: 28
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.65)
                        )
                        .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.8)
                        .padding(3.5)

                    // Physical trait pips: G (granulación) / T (tinción)
                    HStack(spacing: 1.5) {
                        if pigment.isGranulating {
                            traitMicroBadge("G")
                        }
                        if pigment.isHighStaining {
                            traitMicroBadge("T")
                        }
                    }
                    .padding(4.5)

                    if showsHarmonyRing {
                        RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                            .strokeBorder(harmonyRingColor, lineWidth: 1.25)
                    }

                    if isSelected {
                        RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                            .strokeBorder(accentForeground, lineWidth: 2.0)
                    }
                }
                .frame(height: 38)

                VStack(spacing: 1) {
                    Text(pigment.shortDisplayName)
                        .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)

                    Text(pigment.code)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(isSelected ? accentForeground : .secondary.opacity(0.85))
                        .lineLimit(1)
                        .minimumScaleFactor(0.70)
                }
            }
            .saturation(isDimmedByHarmony ? 0.45 : 1.0)
            .opacity(isDimmedByHarmony ? 0.36 : 1.0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: isDimmedByHarmony)
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.94))
        .accessibilityLabel(StudioL10n.string("\(pigment.name), código \(pigment.code)"))
        .accessibilityValue(pigment.traitCaption)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: Text(StudioL10n.string("Depositar en pocillo"))) {
            model.depositPigmentOnTray(slot: pigment.id)
        }
        .draggable("avpp-pigment:\(pigment.id)") {
            HStack(spacing: 6) {
                Circle()
                    .fill(pigment.swatchColor)
                    .frame(width: 18, height: 18)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.75), lineWidth: 1))
                Text(pigment.name)
                    .font(LiquidGlassTokens.Typography.labelSemibold)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 10, shadowY: 3)
        }
        .contextMenu {
            Button(StudioL10n.string("Depositar en pocillo")) {
                model.depositPigmentOnTray(slot: pigment.id)
            }
            Button(StudioL10n.string("Seleccionar pigmento")) {
                model.selectPigmentWell(slot: pigment.id)
            }
        }
        .help(StudioL10n.string("\(pigment.name) (\(pigment.code)) — \(pigment.traitCaption) · Arrastra a la porcelana para depositar"))
    }

    private func traitMicroBadge(_ letter: String) -> some View {
        Text(letter)
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 2.8)
            .padding(.vertical, 0.8)
            .background(Color.black.opacity(0.48), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
    }

    private var activeRecipeSummaryCard: some View {
        let comps = model.activeRecipe.topComponents
        let activeDominant = model.activeRecipe.isCleanWater ? nil : model.activeRecipe.dominantSlot

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                // Pure Display P3 active recipe orb
                Circle()
                    .fill(model.activeDisplayRecipeColor)
                    .frame(width: 34, height: 34)
                    .overlay(
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [Color.white.opacity(0.32), Color.clear],
                                    center: UnitPoint(x: 0.30, y: 0.25),
                                    startRadius: 1,
                                    endRadius: 16
                                )
                            )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.45), lineWidth: 0.9)
                    )
                    .shadow(color: model.activeDisplayRecipeColor.opacity(0.35), radius: 4, y: 1.5)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(model.activeRecipeTitle)
                        .font(LiquidGlassTokens.Typography.bodySemibold)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    if let dom = activeDominant, comps.count <= 1, let meta = model.pigmentMetadata(forSlot: dom) {
                        Text(meta.traitCaption)
                            .font(LiquidGlassTokens.Typography.micro)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(StudioL10n.string("Agua \(Int((model.brushWater * 100).rounded()))% · Carga \(Int((model.brushLoad * 100).rounded()))%"))
                            .font(LiquidGlassTokens.Typography.monoCaption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }

            if !model.activeRecipe.isCleanWater && !comps.isEmpty {
                HStack(spacing: 5) {
                    ForEach(comps.prefix(3), id: \.slot) { comp in
                        if let meta = model.pigmentMetadata(forSlot: comp.slot) {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(meta.swatchColor)
                                    .frame(width: 7, height: 7)
                                Text("\(meta.code) \(Int((comp.fraction * 100).rounded()))%")
                                    .font(LiquidGlassTokens.Typography.monoMicro)
                                    .monospacedDigit()
                            }
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(LiquidGlassTokens.Palette.neutralBadgeFill(for: colorScheme))
                            )
                        }
                    }
                    Spacer(minLength: 0)
                }
            }

            if let dom = activeDominant {
                Button {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    model.depositPigmentOnTray(slot: dom)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down.right.circle.fill")
                            .font(LiquidGlassTokens.Typography.compactMedium)
                            .foregroundStyle(accentForeground)
                        Text(StudioL10n.string("Depositar en pocillo"))
                            .font(LiquidGlassTokens.Typography.captionSemibold)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 5.5)
                    .liquidGlassCard(cornerRadius: 8.5)
                }
                .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.97))
                .help(StudioL10n.string("Deposita una gota fresca de este pigmento directamente en la mesa de mezcla"))
            }
        }
        .padding(9.5)
        .liquidGlassCard(cornerRadius: 13)
    }

    private var waterJarCard: some View {
        WaterJarCrystalCard {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.rinseBrush()
        }
    }

    // MARK: - Right Column (356 pt): Mesa de Mezcla de Porcelana + 8 Saved Ceramic Mini-Wells

    private var rightPorcelainColumn: some View {
        VStack(alignment: .leading, spacing: 9) {
            // Header + Limpiar button
            HStack {
                Text(StudioL10n.string("Mesa de Mezcla de Porcelana"))
                    .font(LiquidGlassTokens.Typography.bodySemibold)
                    .foregroundStyle(.primary)

                Spacer()

                Button {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    model.clearMixingTray()
                } label: {
                    Label(StudioL10n.string("Limpiar"), systemImage: "sparkles")
                        .font(LiquidGlassTokens.Typography.captionMedium)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(LiquidGlassTokens.innerCardFill(for: colorScheme))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(LiquidGlassTokens.bezelRim(for: colorScheme), lineWidth: 0.7)
                        )
                }
                .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.94))
                .help(StudioL10n.string("Limpiar toda la mesa de mezcla de porcelana"))
            }

            // 4-Mode Tactile Traveling Liquid Glass Lens Bar
            LiquidGlassSegmentedControl(
                options: Array(MixingTrayModeChoice.allCases),
                selection: $model.mixingTrayMode,
                cornerRadius: 9,
                padding: 3.5,
                spacing: 4,
                accentForOption: { modeBorderColor($0) },
                helpForOption: { $0.hintText }
            ) { mode, isSelected in
                HStack(spacing: 4.5) {
                    Image(systemName: mode.symbolName)
                        .font(LiquidGlassTokens.Typography.compactSemibold)
                        .foregroundStyle(modeIconColor(mode, selected: isSelected))
                    Text(mode.label)
                        .font(isSelected ? LiquidGlassTokens.Typography.compactSemibold : LiquidGlassTokens.Typography.compactMedium)
                        .lineLimit(1)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
                .foregroundStyle(isSelected ? .primary : .secondary)
            }

            // Sculpted Porcelain Bezel framing the TRUE 1:1 SQUARE 336×336 pt Retina (672px) Mixing Table
            // (100 % pure Display P3 ceramic surface — NEVER glass-tinted or distorted)
            HStack {
                Spacer(minLength: 0)
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.white.opacity(0.14), Color.black.opacity(0.32)]
                                    : [Color.white.opacity(0.96), Color(.displayP3, red: 0.90, green: 0.89, blue: 0.86, opacity: 1.0)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(LiquidGlassTokens.bezelRim(for: colorScheme), lineWidth: 0.9)
                        )
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.12), radius: 10, y: 4)

                    MixingTrayCanvasView(
                        model: model,
                        image: model.mixingTrayImage,
                        revision: model.mixingTrayRevision,
                        mode: model.mixingTrayMode,
                        activeColor: model.activeDisplayRecipeColor,
                        isCleanWater: model.activeRecipe.isCleanWater
                    )
                    .frame(width: 336, height: 336)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .padding(6)
                }
                .frame(width: 348, height: 348)
                Spacer(minLength: 0)
            }

            // Sleek Tira de mezclas guardadas: 8 circular glazed-ceramic mini-wells + Guardar mezcla (+)
            savedMixturesStrip

            // Full non-truncated contextual active mode hint
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: model.mixingTrayMode.symbolName)
                    .font(LiquidGlassTokens.Typography.micro)
                    .foregroundStyle(.secondary)
                    .padding(.top, 1.5)
                Text(model.mixingTrayMode.hintText)
                    .font(LiquidGlassTokens.Typography.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
        }
    }

    private var savedMixturesStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(StudioL10n.string("MEZCLAS GUARDADAS"))
                    .font(LiquidGlassTokens.Typography.tinySemibold)
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    _ = model.saveActiveMixture()
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "plus")
                            .font(LiquidGlassTokens.Typography.tinySemibold)
                        Text(StudioL10n.string("Guardar mezcla"))
                            .font(LiquidGlassTokens.Typography.microSemibold)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule()
                            .fill(accentForeground.opacity(colorScheme == .dark ? 0.24 : 0.14))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(accentForeground.opacity(0.50), lineWidth: 0.75)
                    )
                    .foregroundStyle(accentForeground)
                }
                .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.94))
                .disabled(model.activeRecipe.isCleanWater)
                .opacity(model.activeRecipe.isCleanWater ? 0.45 : 1.0)
                .help(StudioL10n.string("Guardar la receta de pigmentos activa en un pocillo cerámico"))
            }

            HStack(spacing: 8) {
                ForEach(0..<StudioModel.savedMixtureSlotCount, id: \.self) { idx in
                    savedMixtureMiniWell(index: idx)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .liquidGlassWell(cornerRadius: 13)

            if let renameIndex = model.renamingSavedMixtureIndex,
               renameIndex >= 0,
               renameIndex < model.savedMixtures.count,
               let target = model.savedMixtures[renameIndex] {
                savedMixtureInlineRenameBar(index: renameIndex, mixture: target)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: model.renamingSavedMixtureIndex)
    }

    private func savedMixtureInlineRenameBar(index: Int, mixture: SavedMixtureSlot) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(mixture.swatchColor)
                .frame(width: 11, height: 11)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.55), lineWidth: 0.7))

            Text(StudioL10n.string("Pocillo \(index + 1)"))
                .font(LiquidGlassTokens.Typography.microSemibold)
                .foregroundStyle(.secondary)

            TextField(StudioL10n.string("Nombre de la mezcla"), text: $model.savedMixtureRenameDraft)
                .textFieldStyle(.roundedBorder)
                .controlSize(.mini)
                .focused($isRenameFieldFocused)
                .onSubmit {
                    commitSavedMixtureRename(at: index)
                }
                .onExitCommand {
                    cancelSavedMixtureRename()
                }

            Button {
                commitSavedMixtureRename(at: index)
            } label: {
                Image(systemName: "checkmark")
                    .font(LiquidGlassTokens.Typography.iconMicro)
                    .foregroundStyle(accentForeground)
                    .frame(width: 20, height: 20)
                    .background(accentForeground.opacity(colorScheme == .dark ? 0.26 : 0.16), in: Circle())
                    .atelierHitTarget()
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.90))
            .help(StudioL10n.string("Guardar nombre"))

            Button {
                cancelSavedMixtureRename()
            } label: {
                Image(systemName: "xmark")
                    .font(LiquidGlassTokens.Typography.tinySemibold)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(Color.primary.opacity(0.08), in: Circle())
                    .atelierHitTarget()
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.90))
            .help(StudioL10n.string("Cancelar renombrado"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .liquidGlassCard(cornerRadius: 10, isSelected: true, accent: accentForeground)
    }

    private func beginRenamingSavedMixture(at index: Int, currentName: String) {
        model.savedMixtureRenameDraft = currentName
        model.renamingSavedMixtureIndex = index
    }

    private func commitSavedMixtureRename(at index: Int) {
        model.renameSavedMixture(at: index, name: model.savedMixtureRenameDraft)
        model.renamingSavedMixtureIndex = nil
    }

    private func cancelSavedMixtureRename() {
        model.renamingSavedMixtureIndex = nil
    }

    /// 8 Glazed-ceramic saved mixture mini-wells — pure Display P3 swatch fidelity preserved.
    private func savedMixtureMiniWell(index: Int) -> some View {
        let saved = index < model.savedMixtures.count ? model.savedMixtures[index] : nil
        let isRenaming = model.renamingSavedMixtureIndex == index

        return SavedMixtureMiniWellView(
            index: index,
            saved: saved,
            isRenaming: isRenaming,
            isCleanWater: model.activeRecipe.isCleanWater,
            accentForeground: accentForeground,
            onSingleTap: {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                if let activeRename = model.renamingSavedMixtureIndex, activeRename != index {
                    model.renamingSavedMixtureIndex = nil
                }
                if saved != nil {
                    _ = model.loadSavedMixture(at: index)
                } else {
                    _ = model.saveActiveMixture(into: index)
                }
            },
            onDoubleTap: {
                if let saved {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    beginRenamingSavedMixture(at: index, currentName: saved.name)
                }
            },
            onLoad: {
                _ = model.loadSavedMixture(at: index)
            },
            onRename: {
                if let saved {
                    beginRenamingSavedMixture(at: index, currentName: saved.name)
                }
            },
            onSaveHere: {
                _ = model.saveActiveMixture(into: index)
            },
            onClear: {
                if model.renamingSavedMixtureIndex == index {
                    model.renamingSavedMixtureIndex = nil
                }
                model.clearSavedMixture(at: index)
            }
        )
    }

    private func modeIconColor(_ mode: MixingTrayModeChoice, selected: Bool) -> Color {
        guard selected else { return .secondary }
        let cerulean: Color = colorScheme == .dark ? accentForeground : AtelierPalette.ceruleanWet
        let warmAmber: Color = colorScheme == .dark
            ? Color(.displayP3, red: 1.0, green: 0.80, blue: 0.34, opacity: 1.0)
            : AtelierPalette.amberUnsaved
        switch mode {
        case .mixBrush: return model.activeRecipe.isCleanWater ? cerulean : model.activeDisplayRecipeColor
        case .waterDropper: return cerulean
        case .cleanWipe: return warmAmber
        case .sampleOnly: return accentForeground
        }
    }

    private func modeBorderColor(_ mode: MixingTrayModeChoice) -> Color {
        let cerulean: Color = colorScheme == .dark ? accentForeground : AtelierPalette.ceruleanWet
        let warmAmber: Color = colorScheme == .dark
            ? Color(.displayP3, red: 1.0, green: 0.80, blue: 0.34, opacity: 1.0)
            : AtelierPalette.amberUnsaved
        switch mode {
        case .mixBrush: return accentForeground
        case .waterDropper: return cerulean
        case .cleanWipe: return warmAmber
        case .sampleOnly: return accentForeground
        }
    }
}

// MARK: - Crystal Vaso de Agua Card & Hover-Polished Ceramic Mini-Well

private struct WaterJarCrystalCard: View {
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    var body: some View {
        let dark = colorScheme == .dark
        let waterGlowTint: Color = dark
            ? Color(.displayP3, red: 0.38, green: 0.80, blue: 1.0, opacity: 1.0)
            : AtelierPalette.ceruleanWet
        let cardShape = RoundedRectangle(cornerRadius: 13, style: .continuous)

        Button(action: action) {
            HStack(spacing: 10) {
                // Sculpted crystal liquid-glass Vaso de agua medallion
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color(.displayP3, red: 0.94, green: 0.99, blue: 1.0, opacity: 0.96),
                                    Color(.displayP3, red: 0.46, green: 0.80, blue: 0.99, opacity: dark ? 0.78 : 0.70),
                                    Color(.displayP3, red: 0.14, green: 0.56, blue: 0.89, opacity: dark ? 0.62 : 0.50),
                                ],
                                center: UnitPoint(x: 0.34, y: 0.28),
                                startRadius: 1.2,
                                endRadius: 20
                            )
                        )
                        .frame(width: 34, height: 34)
                        .liquidGlassLens(
                            in: Circle(),
                            tint: waterGlowTint.opacity(isHovered ? 0.30 : 0.20),
                            interactive: false,
                            isProminent: isHovered
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(dark ? 0.78 : 0.96),
                                            waterGlowTint.opacity(dark ? 0.68 : 0.45),
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: isHovered ? 1.15 : 0.85
                                )
                        )
                        .shadow(
                            color: waterGlowTint.opacity(isHovered ? (dark ? 0.55 : 0.36) : (dark ? 0.34 : 0.22)),
                            radius: isHovered ? 7.5 : 4.5,
                            y: 1.2
                        )

                    Image(systemName: "drop.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: dark
                                    ? [
                                        Color(.displayP3, red: 0.86, green: 0.96, blue: 1.0, opacity: 1.0),
                                        Color(.displayP3, red: 0.14, green: 0.58, blue: 0.92, opacity: 1.0),
                                    ]
                                    : [
                                        Color(.displayP3, red: 0.26, green: 0.70, blue: 0.96, opacity: 1.0),
                                        AtelierPalette.ceruleanWet,
                                    ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .shadow(color: Color.white.opacity(dark ? 0.32 : 0.55), radius: 1.2, y: -0.5)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(StudioL10n.string("Vaso de agua"))
                        .font(LiquidGlassTokens.Typography.bodySemibold)
                        .foregroundStyle(.primary)
                    Text(StudioL10n.string("Enjuaga el útil con agua limpia (carga 0%)"))
                        .font(LiquidGlassTokens.Typography.micro)
                        .foregroundStyle(dark ? Color.primary.opacity(0.78) : Color.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 2)

                LiquidGlassKeycap(text: "W", isActive: isHovered, accent: waterGlowTint)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8.5)
            .liquidGlassCard(cornerRadius: 13, isSelected: true, accent: waterGlowTint)
            .overlay(
                ZStack {
                    cardShape
                        .inset(by: 0.8)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isHovered ? (dark ? 0.16 : 0.44) : (dark ? 0.10 : 0.28)),
                                    waterGlowTint.opacity(isHovered ? (dark ? 0.14 : 0.08) : 0.02),
                                    Color.clear,
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    if isHovered {
                        cardShape
                            .strokeBorder(
                                waterGlowTint.opacity(dark ? 0.68 : 0.52),
                                lineWidth: 1.0
                            )
                    }
                }
                .allowsHitTesting(false)
            )
            .shadow(
                color: waterGlowTint.opacity(isHovered ? (dark ? 0.34 : 0.24) : (dark ? 0.16 : 0.10)),
                radius: isHovered ? 10 : 5,
                y: isHovered ? 3 : 1.5
            )
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.97))
        .onHover { hovering in
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(LiquidGlassMotion.hoverEase) {
                    isHovered = hovering
                }
            }
        }
        .help(StudioL10n.string("Enjuagar el útil pictórico en el vaso de agua (W)"))
    }
}

/// Single glazed-ceramic saved mixture mini-well with crisp outer rim hover highlight while
/// keeping the inner Display P3 `saved.swatchColor` circle 100 % pure and untouched.
private struct SavedMixtureMiniWellView: View {
    let index: Int
    let saved: SavedMixtureSlot?
    let isRenaming: Bool
    let isCleanWater: Bool
    let accentForeground: Color
    let onSingleTap: () -> Void
    let onDoubleTap: () -> Void
    let onLoad: () -> Void
    let onRename: () -> Void
    let onSaveHere: () -> Void
    let onClear: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    var body: some View {
        let dark = colorScheme == .dark

        ZStack {
            // Glazed ceramic circular rim (high-contrast porcelain bezel in Dark & Light Mode)
            Circle()
                .fill(
                    LinearGradient(
                        colors: dark
                            ? [
                                Color.white.opacity(saved != nil ? (isHovered ? 0.34 : 0.24) : (isHovered ? 0.38 : 0.30)),
                                Color.white.opacity(saved != nil ? (isHovered ? 0.14 : 0.08) : (isHovered ? 0.18 : 0.12)),
                            ]
                            : [
                                Color.white,
                                Color(.displayP3, red: isHovered ? 0.90 : 0.86, green: isHovered ? 0.89 : 0.84, blue: isHovered ? 0.87 : 0.81, opacity: 1.0),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            dark
                                ? Color.white.opacity(saved != nil ? (isHovered ? 0.42 : 0.24) : (isHovered ? 0.46 : 0.28))
                                : Color.black.opacity(isHovered ? 0.18 : 0.12),
                            lineWidth: dark ? 0.9 : 0.75
                        )
                )

            if let saved {
                // 100 % pure Display P3 swatch circle — NEVER tinted or blurred by Liquid Glass
                Circle()
                    .fill(saved.swatchColor)
                    .padding(3.5)
                    .overlay(
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [Color.white.opacity(0.36), Color.clear],
                                    center: UnitPoint(x: 0.30, y: 0.25),
                                    startRadius: 0.5,
                                    endRadius: 11
                                )
                            )
                            .padding(3.5)
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(Color.black.opacity(0.14), lineWidth: 0.5)
                            .padding(3.5)
                    )
            } else {
                // Soft recessed empty ceramic basin with crisp rim legibility in Dark Mode
                Circle()
                    .fill(
                        RadialGradient(
                            colors: dark
                                ? [Color.black.opacity(0.54), Color.white.opacity(isHovered ? 0.18 : 0.12)]
                                : [Color(.displayP3, red: 0.90, green: 0.89, blue: 0.87, opacity: 1.0), Color.white.opacity(0.85)],
                            center: UnitPoint(x: 0.36, y: 0.34),
                            startRadius: 1,
                            endRadius: 13.5
                        )
                    )
                    .padding(3.5)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                dark
                                    ? Color.white.opacity(isHovered ? 0.52 : 0.32)
                                    : Color.primary.opacity(isHovered ? 0.28 : 0.14),
                                style: StrokeStyle(lineWidth: 0.85, dash: [2.2, 2.2])
                            )
                            .padding(4.5)
                    )
                    .overlay(
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(
                                isHovered
                                    ? accentForeground
                                    : (dark ? Color.white.opacity(0.36) : Color.primary.opacity(0.22))
                            )
                    )
            }

            // Crisp outer-rim hover highlight ring (strictly around exterior ceramic bezel)
            if isRenaming {
                Circle()
                    .strokeBorder(accentForeground, lineWidth: 1.8)
            } else if isHovered {
                Circle()
                    .strokeBorder(
                        accentForeground.opacity(dark ? 0.82 : 0.72),
                        lineWidth: 1.25
                    )
            }
        }
        .frame(width: 31, height: 31)
        .scaleEffect(isHovered && !reduceMotion ? 1.06 : 1.0)
        .shadow(
            color: (isHovered ? accentForeground : Color.black)
                .opacity(
                    isHovered
                        ? (dark ? 0.42 : 0.24)
                        : (dark ? (saved != nil ? 0.36 : 0.26) : (saved != nil ? 0.14 : 0.05))
                ),
            radius: isHovered ? 4.5 : (dark ? 3 : 2),
            y: isHovered ? 1.4 : 0.9
        )
        .contentShape(Circle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            saved.map { StudioL10n.string("Pocillo \(index + 1): \($0.name)") }
                ?? StudioL10n.string("Pocillo \(index + 1) vacío")
        )
        .accessibilityHint(
            saved != nil
                ? StudioL10n.string("Pulsa para cargar esta mezcla guardada")
                : StudioL10n.string("Pulsa para guardar la mezcla activa en este pocillo")
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            onSingleTap()
        }
        .accessibilityAction(named: Text(StudioL10n.string("Renombrar mezcla"))) {
            onRename()
        }
        .accessibilityAction(named: Text(StudioL10n.string("Vaciar pocillo"))) {
            onClear()
        }
        .onHover { hovering in
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(LiquidGlassMotion.hoverEase) {
                    isHovered = hovering
                }
            }
        }
        .onTapGesture(count: 2) {
            onDoubleTap()
        }
        .onTapGesture(count: 1) {
            onSingleTap()
        }
        .contextMenu {
            if saved != nil {
                Button(StudioL10n.string("Cargar mezcla")) {
                    onLoad()
                }
                Button(StudioL10n.string("Renombrar…")) {
                    onRename()
                }
                Button(StudioL10n.string("Sobrescribir con mezcla activa")) {
                    onSaveHere()
                }
                .disabled(isCleanWater)
                Divider()
                Button(StudioL10n.string("Vaciar pocillo"), role: .destructive) {
                    onClear()
                }
            } else {
                Button(StudioL10n.string("Guardar mezcla activa aquí")) {
                    onSaveHere()
                }
                .disabled(isCleanWater)
            }
        }
        .help(
            saved.map { StudioL10n.string("Pocillo \(index + 1): \($0.name) — Clic para cargar · doble clic para renombrar") }
                ?? StudioL10n.string("Pocillo \(index + 1) vacío — Clic para guardar la mezcla activa")
        )
    }
}

// MARK: - Discreet `+` Custom Pigment Creator Popover

private struct CustomPigmentSlotChoice: Identifiable, Hashable {
    let id: Int
    let label: String

    static var all: [CustomPigmentSlotChoice] {
        [
            CustomPigmentSlotChoice(id: 14, label: StudioL10n.string("Espacio 15")),
            CustomPigmentSlotChoice(id: 15, label: StudioL10n.string("Espacio 16")),
        ]
    }
}

private struct CustomPigmentCreatorView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme)
    }

    private var slotSelectionBinding: Binding<CustomPigmentSlotChoice> {
        Binding(
            get: {
                CustomPigmentSlotChoice.all.first { $0.id == model.customPigmentSlotDraft }
                    ?? CustomPigmentSlotChoice.all[0]
            },
            set: { model.customPigmentSlotDraft = $0.id }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "paintpalette.fill")
                    .font(LiquidGlassTokens.Typography.bodySemibold)
                    .foregroundStyle(accentForeground)
                Text(StudioL10n.string("Tono personalizado"))
                    .font(LiquidGlassTokens.Typography.controlTitle)
            }

            Text(StudioL10n.string("Sintetiza un pigmento físico de 8 bandas Kubelka-Munk para veladuras o mezclas en el estuche."))
                .font(LiquidGlassTokens.Typography.compactMedium)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text(StudioL10n.string("Nombre del pigmento"))
                    .font(LiquidGlassTokens.Typography.compactMedium)
                    .foregroundStyle(.secondary)
                TextField(StudioL10n.string("Ej. Turquesa mineral"), text: $model.customPigmentNameDraft)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }

            HStack {
                Text(StudioL10n.string("Tono objetivo"))
                    .font(LiquidGlassTokens.Typography.labelMedium)
                Spacer()
                ColorPicker("", selection: $model.customPigmentColorDraft, supportsOpacity: false)
                    .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(StudioL10n.string("Carácter óptico"))
                    .font(LiquidGlassTokens.Typography.compactMedium)
                    .foregroundStyle(.secondary)
                LiquidGlassSegmentedControl(
                    options: Array(CustomOpacityChoice.allCases),
                    selection: $model.customPigmentOpacityDraft,
                    cornerRadius: 7.5,
                    padding: 2.5,
                    spacing: 2.5
                ) { level, selected in
                    Text(level.label)
                        .font(selected ? LiquidGlassTokens.Typography.captionSemibold : LiquidGlassTokens.Typography.captionMedium)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .padding(.vertical, 4)
                        .lineLimit(1)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(StudioL10n.string("Espacio del estuche"))
                    .font(LiquidGlassTokens.Typography.compactMedium)
                    .foregroundStyle(.secondary)
                LiquidGlassSegmentedControl(
                    options: CustomPigmentSlotChoice.all,
                    selection: slotSelectionBinding,
                    cornerRadius: 7.5,
                    padding: 2.5,
                    spacing: 2.5
                ) { choice, selected in
                    Text(choice.label)
                        .font(selected ? LiquidGlassTokens.Typography.captionSemibold : LiquidGlassTokens.Typography.captionMedium)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .padding(.vertical, 4)
                }
            }

            LiquidGlassDivider(.horizontal)

            HStack {
                Spacer()
                Button(StudioL10n.string("Cancelar")) {
                    model.isCustomPigmentPopoverOpen = false
                }
                .liquidGlassNativeButton(prominent: false)
                .controlSize(.small)

                Button(StudioL10n.string("Añadir al estuche")) {
                    commitCustomPigment()
                }
                .liquidGlassNativeButton(prominent: true, tint: accentForeground)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 274)
        .liquidGlassPopoverSurface()
        .onAppear {
            if model.customPigments[14] != nil && model.customPigments[15] == nil {
                model.customPigmentSlotDraft = 15
            }
        }
    }

    private func commitCustomPigment() {
        let nsColor = NSColor(model.customPigmentColorDraft).usingColorSpace(.displayP3)
            ?? NSColor(model.customPigmentColorDraft)
        let r = Float(min(max(nsColor.redComponent, 0.0), 1.0))
        let g = Float(min(max(nsColor.greenComponent, 0.0), 1.0))
        let b = Float(min(max(nsColor.blueComponent, 0.0), 1.0))
        model.defineCustomPigment(
            slot: model.customPigmentSlotDraft,
            displayP3Red: r,
            green: g,
            blue: b,
            opacity: model.customPigmentOpacityDraft,
            name: model.customPigmentNameDraft
        )
        model.isCustomPigmentPopoverOpen = false
    }
}
