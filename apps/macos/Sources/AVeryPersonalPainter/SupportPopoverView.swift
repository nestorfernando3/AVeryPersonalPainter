import AVeryPersonalPainterCore
import AppKit
import SwiftUI

private enum SupportFormatPickerTag: Hashable {
    case preset(CanvasPresetChoice)
    case customEditor
}

/// Liquid Glass Support & Physics Popover exposing all 4 curated Display P3 cotton papers
/// (untouched color-faithful swatches), live paper warmth lens slider, pre-wetting, collapsible
/// crystal gravity/tilt spirit level, drying pause, moisture map, and sheet formats.
struct SupportPopoverView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var _isEditingCustomFormat = SwiftUI.State<Bool>(initialValue: false)
    private var _customWidthText = SwiftUI.State<String>(initialValue: "2048")
    private var _customHeightText = SwiftUI.State<String>(initialValue: "2048")

    private var isEditingCustomFormat: Bool {
        get { _isEditingCustomFormat.wrappedValue }
        nonmutating set { _isEditingCustomFormat.wrappedValue = newValue }
    }

    private var customWidthText: String {
        get { _customWidthText.wrappedValue }
        nonmutating set { _customWidthText.wrappedValue = newValue }
    }

    private var customHeightText: String {
        get { _customHeightText.wrappedValue }
        nonmutating set { _customHeightText.wrappedValue = newValue }
    }

    init(model: StudioModel) {
        self.model = model
    }

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
    }

    private var parsedCustomWidth: Int? {
        Int(customWidthText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var parsedCustomHeight: Int? {
        Int(customHeightText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var validatedCustomDimensions: (width: Int, height: Int)? {
        guard let w = parsedCustomWidth, let h = parsedCustomHeight else { return nil }
        return EngineBridge.validateCustomCanvasDimensions(width: w, height: h)
    }

    private var canvasPresetPickerBinding: Binding<SupportFormatPickerTag> {
        Binding(
            get: {
                isEditingCustomFormat ? .customEditor : .preset(model.canvasPreset)
            },
            set: { selection in
                switch selection {
                case .customEditor:
                    let px = model.canvasPreset.pixelSize
                    customWidthText = String(Int(px.width))
                    customHeightText = String(Int(px.height))
                    isEditingCustomFormat = true
                case .preset(let requested):
                    isEditingCustomFormat = false
                    guard requested != model.canvasPreset else { return }
                    model.isSupportPopoverOpen = false
                    model.requestCanvasPresetChange(requested)
                }
            }
        )
    }

    var body: some View {
        AdaptiveVerticalScrollContainer(maxHeight: 560) {
            popoverContent
        }
        .frame(width: 288)
        .frame(maxHeight: 560)
        .liquidGlassPopoverSurface()
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 10.5) {
            Text(StudioL10n.string("SOPORTE Y FÍSICA"))
                .font(LiquidGlassTokens.Typography.sectionHeader)
                .tracking(0.8)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 5.5) {
                Text(StudioL10n.string("Papel de algodón"))
                    .font(LiquidGlassTokens.Typography.labelSemibold)

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 6.5),
                        GridItem(.flexible(), spacing: 6.5),
                    ],
                    spacing: 6.5
                ) {
                    ForEach(SupportKindChoice.allCases) { kind in
                        paperCard(kind)
                    }
                }
            }

            AtelierSlider(
                title: StudioL10n.string("Calidez del papel"),
                valueText: "\(Int((model.supportWarmth * 100.0).rounded()))%",
                value: Binding(
                    get: { Double(model.supportWarmth) },
                    set: { model.setSupportWarmth(Float($0)) }
                ),
                range: 0.0...1.0,
                style: .warmth
            )

            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.wetEntireSupport()
            } label: {
                let waterTint = LiquidGlassTokens.Palette.wetActive(for: colorScheme, contrast: colorSchemeContrast)
                HStack(spacing: 6.5) {
                    Image(systemName: "humidity.fill")
                        .font(LiquidGlassTokens.Typography.iconSmall)
                        .foregroundStyle(waterTint)
                    Text(StudioL10n.string("Humedecer todo el soporte"))
                        .font(LiquidGlassTokens.Typography.labelMedium)
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .liquidGlassCard(cornerRadius: 10, isSelected: false, accent: waterTint)
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.97))

            LiquidGlassDivider(.horizontal)

            VStack(alignment: .leading, spacing: 6) {
                let degrees = Int(model.gravityAngleDegrees.rounded())
                Button {
                    if reduceMotion {
                        model.isGravityExpanded.toggle()
                    } else {
                        withAnimation(LiquidGlassMotion.lensSpring) {
                            model.isGravityExpanded.toggle()
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "level")
                            .font(LiquidGlassTokens.Typography.compactMedium)
                            .foregroundStyle(.secondary)
                        Text(StudioL10n.string("Nivel de inclinación / gravedad"))
                            .font(LiquidGlassTokens.Typography.labelMedium)
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(verbatim: "\(degrees)°")
                            .font(LiquidGlassTokens.Typography.monoBadge)
                            .monospacedDigit()
                            .foregroundStyle(model.gravityAngleDegrees > 1.0 ? accentForeground : .secondary)
                        Image(systemName: model.isGravityExpanded ? "chevron.up" : "chevron.down")
                            .font(LiquidGlassTokens.Typography.tinySemibold)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StudioL10n.string("Nivel de inclinación y gravedad"))
                .accessibilityValue(
                    model.isGravityExpanded
                        ? StudioL10n.string("\(degrees) grados, expandido")
                        : StudioL10n.string("\(degrees) grados, contraído")
                )

                if model.isGravityExpanded {
                    GravityLevelView(model: model)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }
            }

            LiquidGlassDivider(.horizontal)

            VStack(alignment: .leading, spacing: 7) {
                AquaGlassToggle(
                    StudioL10n.string("Pausar secado"),
                    systemImage: "pause.circle",
                    isOn: $model.dryingPaused,
                    help: StudioL10n.string("Congela la evaporación del agua en el soporte")
                )

                AquaGlassToggle(
                    StudioL10n.string("Mapa de humedad"),
                    systemImage: "drop.halffull",
                    isOn: $model.renderMoistureMap,
                    help: StudioL10n.string("Visualiza la distribución de agua húmeda sobre el algodón")
                )
            }

            LiquidGlassDivider(.horizontal)

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(StudioL10n.string("Formato del pliego"))
                        .font(LiquidGlassTokens.Typography.labelSemibold)
                    Spacer()
                    Text(model.canvasPreset.detailLabel)
                        .font(LiquidGlassTokens.Typography.monoCaption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Picker(StudioL10n.string("Formato del pliego"), selection: canvasPresetPickerBinding) {
                    ForEach(CanvasPresetChoice.allCases) { preset in
                        Text("\(preset.label) (\(preset.detailLabel))")
                            .tag(SupportFormatPickerTag.preset(preset))
                    }
                    if model.canvasPreset.isCustom {
                        Text("\(model.canvasPreset.label) (\(model.canvasPreset.detailLabel))")
                            .tag(SupportFormatPickerTag.preset(model.canvasPreset))
                    }
                    Divider()
                    Text(StudioL10n.string("Personalizado…"))
                        .tag(SupportFormatPickerTag.customEditor)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel(StudioL10n.string("Formato del pliego"))
                .accessibilityHint(StudioL10n.string("Elegir otro formato solicita confirmación para crear un pliego nuevo"))

                if isEditingCustomFormat {
                    customFormatEditor
                }

                Text(StudioL10n.string("Cambiar el formato crea un pliego nuevo previa confirmación."))
                    .font(LiquidGlassTokens.Typography.tiny)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(13)
    }

    private var customFormatEditor: some View {
        let valid = validatedCustomDimensions
        let tiles = valid.map { ($0.width / 64) * ($0.height / 64) }
        let needsSnap = valid.map { $0.width != parsedCustomWidth || $0.height != parsedCustomHeight } ?? false
        let warningColor = LiquidGlassTokens.Palette.destructive(for: colorScheme, contrast: colorSchemeContrast)
        let targetPreset = valid.map { CanvasPresetChoice.custom(width: $0.width, height: $0.height) }
        let canApply = targetPreset != nil && targetPreset != model.canvasPreset

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(StudioL10n.string("Ancho (px)"))
                        .font(LiquidGlassTokens.Typography.micro)
                        .foregroundStyle(.secondary)
                    TextField(StudioL10n.string("Ancho (px)"), text: _customWidthText.projectedValue)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.mini)
                        .monospacedDigit()
                        .accessibilityLabel(StudioL10n.string("Ancho personalizado en píxeles"))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(StudioL10n.string("Alto (px)"))
                        .font(LiquidGlassTokens.Typography.micro)
                        .foregroundStyle(.secondary)
                    TextField(StudioL10n.string("Alto (px)"), text: _customHeightText.projectedValue)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.mini)
                        .monospacedDigit()
                        .accessibilityLabel(StudioL10n.string("Alto personalizado en píxeles"))
                }
            }

            if let valid, let tiles {
                HStack(spacing: 4) {
                    Text(
                        needsSnap
                            ? StudioL10n.string("Ajuste 64 px: \(valid.width) × \(valid.height) px")
                            : StudioL10n.string("Múltiplo de 64 px (512–8192 px)")
                    )
                    .font(LiquidGlassTokens.Typography.micro)
                    .monospacedDigit()
                    .foregroundStyle(needsSnap ? accentForeground : .secondary)

                    Spacer(minLength: 4)

                    Text(StudioL10n.string("\(tiles) / 4096 teselas"))
                        .font(LiquidGlassTokens.Typography.monoMicro)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(StudioL10n.string("Usa valores entre 512 y 8192 px sin superar 4096 teselas de 64 px."))
                    .font(LiquidGlassTokens.Typography.micro)
                    .foregroundStyle(warningColor)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                Spacer()
                Button(StudioL10n.string("Cancelar")) {
                    isEditingCustomFormat = false
                }
                .controlSize(.small)
                .liquidGlassNativeButton(prominent: false)

                Button(StudioL10n.string("Aplicar formato")) {
                    guard let requested = targetPreset, requested != model.canvasPreset else { return }
                    isEditingCustomFormat = false
                    model.isSupportPopoverOpen = false
                    model.requestCanvasPresetChange(requested)
                }
                .controlSize(.small)
                .liquidGlassNativeButton(prominent: true)
                .disabled(!canApply)
            }
        }
        .padding(8)
        .liquidGlassCard(cornerRadius: 9, isSelected: true, accent: accentForeground)
    }

    private func paperCard(_ kind: SupportKindChoice) -> some View {
        let selected = model.supportKind == kind
        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.setSupport(kind: kind)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    CottonPaperSwatchView(
                        kind: kind,
                        warmth: selected ? model.supportWarmth : kind.defaultWarmth,
                        cornerRadius: 7
                    )
                    .frame(height: 44)

                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(LiquidGlassTokens.Typography.iconCompact)
                            .foregroundStyle(accentForeground)
                            .background(
                                Circle()
                                    .fill(
                                        colorScheme == .dark
                                            ? Color.black.opacity(0.75)
                                            : Color.white.opacity(0.92)
                                    )
                                    .padding(1.5)
                            )
                            .padding(5)
                    }
                }

                Text(kind.label)
                    .font(LiquidGlassTokens.Typography.compactSemibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(kind.caption)
                    .font(LiquidGlassTokens.Typography.nano)
                    .foregroundStyle((selected && colorScheme == .dark) ? Color.primary.opacity(0.78) : Color.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlassCard(cornerRadius: 12, isSelected: selected, accent: accentForeground)
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.965))
        .accessibilityLabel("\(kind.label), \(kind.caption)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
