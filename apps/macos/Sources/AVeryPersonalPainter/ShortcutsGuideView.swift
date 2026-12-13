import AVeryPersonalPainterCore
import SwiftUI

/// Calm, museum-grade 2-column Liquid Glass Atelier Shortcuts & Gestures reference sheet (`⌘/`),
/// driven directly from `ShortcutsCatalog` so menus, canvas shortcuts, and this guide never drift.
struct ShortcutsGuideView: View {
    @Binding var isPresented: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let accentForeground = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.clear)
                        .frame(width: 36, height: 36)
                        .liquidGlassCard(cornerRadius: 11, isSelected: true, accent: accentForeground)
                    Image(systemName: "paintbrush.pointed.fill")
                        .font(LiquidGlassTokens.Typography.iconLarge)
                        .foregroundStyle(accentForeground)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(StudioL10n.string("Guía del estudio y atajos"))
                        .font(LiquidGlassTokens.Typography.sheetTitle)
                    Text(StudioL10n.string("Gestos bimanuales, porcelana de mezcla y control fluido del soporte."))
                        .font(LiquidGlassTokens.Typography.body)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button(StudioL10n.string("Listo")) {
                    isPresented = false
                }
                .liquidGlassNativeButton(prominent: true)
                .controlSize(.regular)
                .keyboardShortcut(.cancelAction)
            }

            LiquidGlassDivider(.horizontal)

            ScrollView(.vertical, showsIndicators: true) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 14) {
                        shortcutSection(for: .brushesAndStroke)
                        shortcutSection(for: .paletteAndPhysics)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 14) {
                        shortcutSection(for: .navigationAndCanvas)
                        shortcutSection(for: .layersAndFile)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 540)
        }
        .padding(20)
        .frame(width: 720)
        .liquidGlassPopoverSurface()
    }

    private func shortcutSection(for category: StudioShortcutCategory) -> some View {
        let entries = ShortcutsCatalog.entries(in: category)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5.5) {
                Image(systemName: category.symbolName)
                    .font(LiquidGlassTokens.Typography.sectionHeader)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(category.sectionTitle)
                    .font(LiquidGlassTokens.Typography.sectionHeader)
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
            }
            .accessibilityAddTraits(.isHeader)

            VStack(spacing: 6) {
                ForEach(entries) { entry in
                    HStack(alignment: .center, spacing: 10) {
                        Text(entry.guideLabel)
                            .font(LiquidGlassTokens.Typography.label)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer(minLength: 6)
                        LiquidGlassKeycap(text: entry.displayKeys)
                            .fixedSize()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(entry.guideLabel): \(entry.displayKeys)")
                }
            }
            .padding(10.5)
            .liquidGlassWell(cornerRadius: 13)
        }
    }
}
