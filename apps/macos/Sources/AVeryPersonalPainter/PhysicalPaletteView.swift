import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Museum-grade ergonomic horizontal floating Porcelain Godete (`676 pt` wide) that hugs its
/// content vertically with zero dead space:
/// - Left Column (`276 pt`): Curated Estuche de pigmentos (Clásico / Paisaje / Botánico),
///   draggable sculpted porcelain pans with direct pan-to-well deposit, Active Recipe Summary Card,
///   and illustrated glass Vaso de agua (`W`).
/// - Right Column (`356 pt`): Mesa de Mezcla de Porcelana with 4 tactile mixing modes,
///   true 1:1 SQUARE `336×336 pt` Retina (`672×672`) ceramic surface, and the 8 glazed-ceramic
///   Saved Mixture mini-wells strip directly underneath.
struct PhysicalPaletteView: View {
    @Bindable var model: StudioModel
    var maxAvailableHeight: CGFloat = 760
    @Environment(\.colorScheme) private var colorScheme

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
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(.regularMaterial)
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        colorScheme == .dark
                            ? Color(.displayP3, red: 0.145, green: 0.140, blue: 0.132, opacity: 0.56)
                            : Color(.displayP3, red: 0.985, green: 0.978, blue: 0.964, opacity: 0.70)
                    )
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(AtelierPalette.topEdgeSpecular(for: colorScheme), lineWidth: 0.95)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.40 : 0.18), radius: 28, y: 12)
        .onAppear {
            model.refreshMixingTrayImage()
        }
    }

    private var paletteContent: some View {
        VStack(alignment: .leading, spacing: 11) {
            headerBar

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.75)

            HStack(alignment: .top, spacing: 14) {
                leftPigmentColumn
                    .frame(width: 276)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 0.75)

                rightPorcelainColumn
                    .frame(width: 356)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 676)
    }

    // MARK: - Top Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "paintpalette.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AtelierPalette.warmTerracotta)
                Text("PALETA FÍSICA · GODETE DE PORCELANA")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.85)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                model.isPalettePinned.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: model.isPalettePinned ? "pin.fill" : "pin")
                        .font(.system(size: 10, weight: .semibold))
                    Text(model.isPalettePinned ? "Fijada" : "Fijar")
                        .font(.system(size: 10, weight: .medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    Capsule()
                        .fill(model.isPalettePinned ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                )
                .foregroundStyle(model.isPalettePinned ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .help("Mantener la paleta abierta al tocar el soporte")

            Button {
                model.togglePalette()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 23, height: 23)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help("Cerrar paleta física (P)")
        }
    }

    // MARK: - Left Column (276 pt): Estuche de Pigmentos + Active Recipe + Vaso de Agua

    private var leftPigmentColumn: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Estuche header + 3 warm set-selector pills
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Estuche de pigmentos")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("\(model.visibleFactoryPigments().count + model.customPigments.count) pastillas")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }

                HStack(spacing: 4) {
                    ForEach(PigmentSetChoice.allCases) { set in
                        let selected = model.selectedPigmentSet == set
                        Button {
                            withAnimation(.snappy(duration: 0.16)) {
                                model.selectedPigmentSet = set
                            }
                        } label: {
                            Text(set.shortLabel)
                                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(
                                            selected
                                                ? Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.90 : 0.98)
                                                : Color.clear
                                        )
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(selected ? Color.primary.opacity(0.10) : Color.clear, lineWidth: 0.7)
                                )
                                .foregroundStyle(selected ? .primary : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Sculpted porcelain half-pan grid (draggable directly onto the porcelain tray!)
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
                                .fill(Color.primary.opacity(0.04))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                        .strokeBorder(
                                            style: StrokeStyle(lineWidth: 0.9, dash: [3, 2.5])
                                        )
                                        .foregroundStyle(Color.primary.opacity(0.24))
                                )
                                .frame(height: 38)

                            Image(systemName: "plus")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                        }

                        Text("Tono +")
                            .font(.system(size: 8.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .help("Añadir pigmento personalizado al estuche (espacios 15–16)")
                .popover(isPresented: $model.isCustomPigmentPopoverOpen, arrowEdge: .trailing) {
                    CustomPigmentCreatorView(model: model)
                }
            }

            // Active Recipe Summary Card + 1-click deposit into porcelain well
            activeRecipeSummaryCard

            // Illustrated glass Vaso de agua (W)
            waterJarCard
        }
    }

    private func porcelainPanWell(pigment: PigmentMetadata, isSelected: Bool) -> some View {
        Button {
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
                                    ? [Color.white.opacity(0.11), Color.black.opacity(0.25)]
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

                    // Recessed pigment cake with subtle luminous glaze sheen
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

                    if isSelected {
                        RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2.0)
                    }
                }
                .frame(height: 38)

                Text(pigment.code)
                    .font(.system(size: 8.5, weight: isSelected ? .bold : .medium, design: .monospaced))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .buttonStyle(.plain)
        .draggable("avpp-pigment:\(pigment.id)") {
            HStack(spacing: 6) {
                Circle()
                    .fill(pigment.swatchColor)
                    .frame(width: 18, height: 18)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.75), lineWidth: 1))
                Text(pigment.name)
                    .font(.system(size: 11, weight: .semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
        }
        .contextMenu {
            Button("Depositar en pocillo") {
                model.depositPigmentOnTray(slot: pigment.id)
            }
            Button("Seleccionar pigmento") {
                model.selectPigmentWell(slot: pigment.id)
            }
        }
        .help("\(pigment.name) (\(pigment.code)) — \(pigment.traitCaption) · Arrastra a la porcelana para depositar")
    }

    private func traitMicroBadge(_ letter: String) -> some View {
        Text(letter)
            .font(.system(size: 7.2, weight: .bold, design: .rounded))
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
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    if let dom = activeDominant, comps.count <= 1, let meta = model.pigmentMetadata(forSlot: dom) {
                        Text(meta.traitCaption)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Agua \(Int((model.brushWater * 100).rounded()))% · Carga \(Int((model.brushLoad * 100).rounded()))%")
                            .font(.system(size: 9.5, design: .monospaced))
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
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .monospacedDigit()
                            }
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.06), in: Capsule())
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
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.accentColor)
                        Text("Depositar en pocillo")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7)
                    )
                }
                .buttonStyle(.plain)
                .help("Deposita una gota fresca de este pigmento directamente en la mesa de mezcla")
            }
        }
        .padding(9.5)
        .background(Color.primary.opacity(0.042), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }

    private var waterJarCard: some View {
        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.rinseBrush()
        } label: {
            HStack(spacing: 10) {
                // Illustrated glass Vaso de agua medallion
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color(.displayP3, red: 0.90, green: 0.97, blue: 1.0, opacity: 0.95),
                                    Color(.displayP3, red: 0.45, green: 0.78, blue: 0.96, opacity: 0.65),
                                    Color(.displayP3, red: 0.18, green: 0.56, blue: 0.86, opacity: 0.45),
                                ],
                                center: UnitPoint(x: 0.34, y: 0.28),
                                startRadius: 1.5,
                                endRadius: 20
                            )
                        )
                        .frame(width: 34, height: 34)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(0.55), lineWidth: 1.1)
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(AtelierPalette.ceruleanWet.opacity(0.32), lineWidth: 0.8)
                                .padding(-1.5)
                        )

                    Image(systemName: "drop.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(AtelierPalette.ceruleanWet)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Vaso de agua")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("Enjuaga el útil con agua limpia (carga 0%)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 2)

                Text("W")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8.5)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(AtelierPalette.ceruleanWet.opacity(colorScheme == .dark ? 0.12 : 0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(AtelierPalette.ceruleanWet.opacity(0.24), lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
        .help("Enjuagar el útil pictórico en el vaso de agua (W)")
    }

    // MARK: - Right Column (356 pt): Mesa de Mezcla de Porcelana + 8 Saved Ceramic Mini-Wells

    private var rightPorcelainColumn: some View {
        VStack(alignment: .leading, spacing: 9) {
            // Header + Limpiar button
            HStack {
                Text("Mesa de Mezcla de Porcelana")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer()

                Button {
                    model.clearMixingTray()
                } label: {
                    Label("Limpiar", systemImage: "sparkles")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Limpiar toda la mesa de mezcla de porcelana")
            }

            // 4-Mode Tactile Segmented Pill Bar
            HStack(spacing: 4) {
                ForEach(MixingTrayModeChoice.allCases) { mode in
                    let isSelected = model.mixingTrayMode == mode
                    Button {
                        withAnimation(.snappy(duration: 0.16)) {
                            model.mixingTrayMode = mode
                        }
                    } label: {
                        HStack(spacing: 4.5) {
                            Image(systemName: mode.symbolName)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(modeIconColor(mode, selected: isSelected))
                            Text(mode.label)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(
                                    isSelected
                                        ? Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.92 : 0.98)
                                        : Color.clear
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(
                                    isSelected ? modeBorderColor(mode) : Color.clear,
                                    lineWidth: 0.9
                                )
                        )
                        .foregroundStyle(isSelected ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(mode.hintText)
                }
            }
            .padding(3.5)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            // Sculpted Porcelain Bezel framing the TRUE 1:1 SQUARE 336×336 pt Retina (672px) Mixing Table
            HStack {
                Spacer(minLength: 0)
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.white.opacity(0.10), Color.black.opacity(0.32)]
                                    : [Color.white.opacity(0.95), Color(.displayP3, red: 0.90, green: 0.89, blue: 0.86, opacity: 1.0)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.black.opacity(colorScheme == .dark ? 0.40 : 0.10), lineWidth: 0.9)
                        )
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.10), radius: 10, y: 4)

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
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .padding(.top, 1.5)
                Text(model.mixingTrayMode.hintText)
                    .font(.system(size: 9.5))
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
                Text("MEZCLAS GUARDADAS")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    _ = model.saveActiveMixture()
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .bold))
                        Text("Guardar mezcla")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(model.activeRecipe.isCleanWater)
                .opacity(model.activeRecipe.isCleanWater ? 0.45 : 1.0)
                .help("Guardar la receta de pigmentos activa en un pocillo cerámico")
            }

            HStack(spacing: 8) {
                ForEach(0..<StudioModel.savedMixtureSlotCount, id: \.self) { idx in
                    savedMixtureMiniWell(index: idx)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        colorScheme == .dark
                            ? Color.white.opacity(0.045)
                            : Color(.displayP3, red: 0.94, green: 0.93, blue: 0.91, opacity: 0.72)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
        }
    }

    private func savedMixtureMiniWell(index: Int) -> some View {
        let saved = index < model.savedMixtures.count ? model.savedMixtures[index] : nil
        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            if saved != nil {
                _ = model.loadSavedMixture(at: index)
            } else {
                _ = model.saveActiveMixture(into: index)
            }
        } label: {
            ZStack {
                // Glazed ceramic circular rim
                Circle()
                    .fill(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.14), Color.black.opacity(0.32)]
                                : [Color.white, Color(.displayP3, red: 0.86, green: 0.84, blue: 0.81, opacity: 1.0)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(Color.black.opacity(colorScheme == .dark ? 0.36 : 0.12), lineWidth: 0.75)
                    )

                if let saved {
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
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: colorScheme == .dark
                                    ? [Color.black.opacity(0.28), Color.white.opacity(0.06)]
                                    : [Color(.displayP3, red: 0.90, green: 0.89, blue: 0.87, opacity: 1.0), Color.white.opacity(0.85)],
                                center: UnitPoint(x: 0.35, y: 0.35),
                                startRadius: 1,
                                endRadius: 14
                            )
                        )
                        .padding(3.5)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(0.10), style: StrokeStyle(lineWidth: 0.7, dash: [2, 2]))
                                .padding(4.5)
                        )
                }
            }
            .frame(width: 31, height: 31)
            .shadow(color: .black.opacity(saved != nil ? 0.14 : 0.05), radius: 2, y: 0.8)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if saved != nil {
                Button("Cargar mezcla") {
                    _ = model.loadSavedMixture(at: index)
                }
                Button("Sobrescribir con mezcla activa") {
                    _ = model.saveActiveMixture(into: index)
                }
                .disabled(model.activeRecipe.isCleanWater)
                Divider()
                Button("Vaciar pocillo", role: .destructive) {
                    model.clearSavedMixture(at: index)
                }
            } else {
                Button("Guardar mezcla activa aquí") {
                    _ = model.saveActiveMixture(into: index)
                }
                .disabled(model.activeRecipe.isCleanWater)
            }
        }
        .help(
            saved.map { "Pocillo \(index + 1): \($0.name) — Clic para cargar · clic derecho para vaciar" }
                ?? "Pocillo \(index + 1) vacío — Clic para guardar la mezcla activa"
        )
    }

    private func modeIconColor(_ mode: MixingTrayModeChoice, selected: Bool) -> Color {
        guard selected else { return .secondary }
        switch mode {
        case .mixBrush: return model.activeRecipe.isCleanWater ? AtelierPalette.ceruleanWet : model.activeDisplayRecipeColor
        case .waterDropper: return AtelierPalette.ceruleanWet
        case .cleanWipe: return AtelierPalette.amberUnsaved
        case .sampleOnly: return .accentColor
        }
    }

    private func modeBorderColor(_ mode: MixingTrayModeChoice) -> Color {
        switch mode {
        case .mixBrush: return Color.accentColor.opacity(0.45)
        case .waterDropper: return AtelierPalette.ceruleanWet.opacity(0.55)
        case .cleanWipe: return AtelierPalette.amberUnsaved.opacity(0.50)
        case .sampleOnly: return Color.accentColor.opacity(0.55)
        }
    }
}

// MARK: - Discreet `+` Custom Pigment Creator Popover

private struct CustomPigmentCreatorView: View {
    @Bindable var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tono personalizado")
                .font(.system(size: 12.5, weight: .semibold))

            Text("Sintetiza un pigmento físico de 8 bandas Kubelka-Munk para veladuras o mezclas en el estuche.")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Nombre del pigmento")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("Ej. Turquesa mineral", text: $model.customPigmentNameDraft)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }

            HStack {
                Text("Tono objetivo")
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                ColorPicker("", selection: $model.customPigmentColorDraft, supportsOpacity: false)
                    .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Carácter óptico")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker("Carácter óptico", selection: $model.customPigmentOpacityDraft) {
                    ForEach(CustomOpacityChoice.allCases) { level in
                        Text(level.label).tag(level)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }

            HStack {
                Text("Espacio del estuche")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Espacio", selection: $model.customPigmentSlotDraft) {
                    Text("Espacio 15").tag(14)
                    Text("Espacio 16").tag(15)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 150)
            }

            HStack {
                Spacer()
                Button("Cancelar") {
                    model.isCustomPigmentPopoverOpen = false
                }
                .controlSize(.small)

                Button("Añadir al estuche") {
                    commitCustomPigment()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 268)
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
