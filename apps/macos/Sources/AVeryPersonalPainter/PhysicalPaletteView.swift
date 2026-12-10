import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Collapsible "Godete Primero" Physical Palette uniting:
/// 1) Estuche de pigmentos (3 factory sets + ceramic half-pans + custom `+` tone slots 14/15),
/// 2) Bandeja de mezcla cerámica (`512×512`), and
/// 3) Vaso de agua (`W`) for instant brush rinse.
struct PhysicalPaletteView: View {
    @Bindable var model: StudioModel

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 7), count: 5)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar
            hairline
            pigmentCaseZone
            hairline
            mixingTrayZone
            hairline
            waterJarZone
        }
        .padding(14)
        .frame(width: 316)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.16), radius: 22, y: 10)
        .onAppear {
            model.refreshMixingTrayImage()
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.75)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("PALETA FÍSICA")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)

            Spacer()

            Button {
                model.isPalettePinned.toggle()
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: model.isPalettePinned ? "pin.fill" : "pin")
                        .font(.system(size: 10, weight: .semibold))
                    Text(model.isPalettePinned ? "Fijada" : "Fijar")
                        .font(.system(size: 10, weight: .medium))
                }
                .padding(.horizontal, 7)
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
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help("Cerrar paleta física (P)")
        }
    }

    // MARK: - Zone 1: Estuche de pigmentos

    private var pigmentCaseZone: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text("Estuche de pigmentos")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer()

                Picker("Estuche", selection: $model.selectedPigmentSet) {
                    ForEach(PigmentSetChoice.allCases) { set in
                        Text(set.label).tag(set)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.mini)
            }

            let visiblePigments = model.visibleFactoryPigments()
            let activeDominant = model.activeRecipe.isCleanWater ? nil : model.activeRecipe.dominantSlot

            LazyVGrid(columns: columns, spacing: 7) {
                ForEach(visiblePigments) { pigment in
                    halfPanWell(
                        pigment: pigment,
                        isSelected: activeDominant == pigment.id && model.activeRecipe.topComponents.count <= 1
                    )
                }

                // Custom slots 14 & 15 (if defined)
                ForEach([14, 15], id: \.self) { slot in
                    if let custom = model.customPigments[slot] {
                        halfPanWell(
                            pigment: custom,
                            isSelected: activeDominant == slot && model.activeRecipe.topComponents.count <= 1
                        )
                    }
                }

                // Discreet `+` custom tone creator well
                Button {
                    model.isCustomPigmentPopoverOpen.toggle()
                } label: {
                    VStack(spacing: 3) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.045))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            style: StrokeStyle(lineWidth: 0.9, dash: [3, 2.5])
                                        )
                                        .foregroundStyle(Color.primary.opacity(0.22))
                                )
                                .frame(height: 36)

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
                .help("Añadir tono personalizado al estuche (espacios 15–16)")
                .popover(isPresented: $model.isCustomPigmentPopoverOpen, arrowEdge: .trailing) {
                    CustomPigmentCreatorView(model: model)
                }
            }

            // Active pigment detail caption
            if let dom = activeDominant, let meta = model.pigmentMetadata(forSlot: dom) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(meta.swatchColor)
                        .frame(width: 8, height: 8)
                    Text(meta.name)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(meta.traitCaption)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func halfPanWell(pigment: PigmentMetadata, isSelected: Bool) -> some View {
        Button {
            model.selectPigmentWell(slot: pigment.id)
        } label: {
            VStack(spacing: 3) {
                ZStack(alignment: .topTrailing) {
                    // Ceramic pan casing
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .fill(Color.primary.opacity(0.065))
                        .frame(height: 36)

                    // Pigment cake inside porcelain half-pan
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(
                            RadialGradient(
                                colors: [
                                    pigment.swatchHighlight,
                                    pigment.swatchColor,
                                    pigment.swatchDeep,
                                ],
                                center: UnitPoint(x: 0.35, y: 0.30),
                                startRadius: 2,
                                endRadius: 28
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.65)
                        )
                        .padding(3.5)

                    // Subtle physical trait indicators: G (granulación) / T (tinción)
                    HStack(spacing: 2) {
                        if pigment.isGranulating {
                            traitMicroBadge("G")
                        }
                        if pigment.isHighStaining {
                            traitMicroBadge("T")
                        }
                    }
                    .padding(4.5)

                    if isSelected {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                    }
                }
                .frame(height: 36)

                Text(pigment.code)
                    .font(.system(size: 8.5, weight: isSelected ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .buttonStyle(.plain)
        .help("\(pigment.name) (\(pigment.code)) — \(pigment.traitCaption)")
    }

    private func traitMicroBadge(_ letter: String) -> some View {
        Text(letter)
            .font(.system(size: 7.5, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
    }

    // MARK: - Zone 2: Bandeja de mezcla cerámica

    private var mixingTrayZone: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Bandeja de mezcla")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer()

                Button {
                    model.clearMixingTray()
                } label: {
                    Label("Limpiar bandeja", systemImage: "sparkles")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.055), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Limpiar toda la superficie cerámica de mezcla")
            }

            MixingTrayCanvasView(
                model: model,
                image: model.mixingTrayImage,
                revision: model.mixingTrayRevision
            )
            .frame(height: 178)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.9)
            )
            .shadow(color: .black.opacity(0.08), radius: 4, y: 1)

            // Active recipe chips + subtle hint
            HStack(spacing: 6) {
                let comps = model.activeRecipe.topComponents
                if comps.isEmpty || model.activeRecipe.isCleanWater {
                    Text("Arrastra para mezclar · clic derecho para tomar receta")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(comps, id: \.slot) { comp in
                        if let meta = model.pigmentMetadata(forSlot: comp.slot) {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(meta.swatchColor)
                                    .frame(width: 7, height: 7)
                                Text("\(meta.code) \(Int((comp.fraction * 100).rounded()))%")
                                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                                    .monospacedDigit()
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(0.055), in: Capsule())
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Zone 3: Vaso de agua

    private var waterJarZone: some View {
        Button {
            model.rinseBrush()
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color(.displayP3, red: 0.85, green: 0.95, blue: 1.0, opacity: 0.9),
                                    Color(.displayP3, red: 0.48, green: 0.78, blue: 0.95, opacity: 0.55),
                                ],
                                center: UnitPoint(x: 0.35, y: 0.30),
                                startRadius: 2,
                                endRadius: 18
                            )
                        )
                        .frame(width: 28, height: 28)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8)
                        )

                    Image(systemName: "drop.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(.displayP3, red: 0.14, green: 0.52, blue: 0.82, opacity: 1.0))
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Vaso de agua")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("Enjuaga el útil con agua limpia (carga 0%)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text("W")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .help("Enjuagar el útil pictórico en el vaso de agua (W)")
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
