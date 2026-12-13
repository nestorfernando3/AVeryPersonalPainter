import AVeryPersonalPainterCore
import SwiftUI

/// First-launch welcome card: four physical-studio gestures that are hard to discover on their own.
/// Dismissed once (persisted), reopenable from Help ▸ Bienvenida al estudio.
struct WelcomeTipsView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private struct Tip: Identifiable {
        let id: Int
        let symbol: String
        let title: String
        let detail: String
    }

    private var tips: [Tip] {
        [
            Tip(
                id: 0,
                symbol: "paintbrush.pointed",
                title: StudioL10n.string("Pinta con agua real"),
                detail: StudioL10n.string("El pigmento fluye mientras el papel está húmedo. Pulsa D para secar la capa al instante.")
            ),
            Tip(
                id: 1,
                symbol: "drop",
                title: StudioL10n.string("Enjuaga el pincel"),
                detail: StudioL10n.string("Pulsa W para lavar el útil en el vaso de agua antes de cambiar de color.")
            ),
            Tip(
                id: 2,
                symbol: "level",
                title: StudioL10n.string("Inclina el pliego"),
                detail: StudioL10n.string("Abre el nivel en Física del estudio para que la gravedad arrastre los lavados.")
            ),
            Tip(
                id: 3,
                symbol: "eyedropper",
                title: StudioL10n.string("Toma la receta del papel"),
                detail: StudioL10n.string("Pulsa I sobre el lienzo para recuperar los pigmentos de una mezcla.")
            ),
        ]
    }

    var body: some View {
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(StudioL10n.string("Bienvenida al estudio"))
                    .font(LiquidGlassTokens.Typography.sheetTitle)
                Text(StudioL10n.string("Cuatro gestos para empezar. Todos los atajos están en la guía (⌘/)."))
                    .font(LiquidGlassTokens.Typography.body)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 12) {
                ForEach(tips) { tip in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: tip.symbol)
                            .font(LiquidGlassTokens.Typography.iconLarge)
                            .foregroundStyle(accent)
                            .frame(width: 24, height: 24)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tip.title)
                                .font(LiquidGlassTokens.Typography.bodySemibold)
                            Text(tip.detail)
                                .font(LiquidGlassTokens.Typography.body)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            HStack {
                Button(StudioL10n.string("Ver todos los atajos")) {
                    model.dismissWelcome()
                    model.isShortcutsGuideOpen = true
                }
                .buttonStyle(.borderless)
                Spacer()
                Button(StudioL10n.string("Empezar a pintar")) {
                    model.dismissWelcome()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 400)
        .liquidGlassPanel(cornerRadius: 20)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(StudioL10n.string("Bienvenida al estudio"))
    }
}
