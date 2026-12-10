import AVeryPersonalPainterCore
import AppKit
import SwiftUI

@MainActor
private final class AquaDockHoverState: ObservableObject {
    @Published var hoveredID: String?
}

/// Slender floating vertical crystal Liquid Glass tool capsule (`width: 54 pt`) positioned along the
/// canvas margin (LEFT by default for right-handed artists, cleanly mirrored to RIGHT for left-handed).
/// Houses 11 sculptural fine-line aquatic glass instrument controls matching the AQUA • Atelier studio.
struct AquaToolDockView: View {
    @Bindable var model: StudioModel
    var popoverEdge: Edge = .trailing

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var hoverState = AquaDockHoverState()

    private var isToolModified: Bool {
        model.isToolModifiedFromDefault(model.selectedTool)
    }

    var body: some View {
        VStack(spacing: 0) {
            // 1. Pincel de Agua
            dockButton(
                id: "waterBrush",
                isActive: isToolActive(.waterBrush),
                help: "Pincel de Agua · rehumedece, funde y crea floraciones",
                accessibilityLabel: "Pincel de Agua"
            ) {
                model.selectTool(.waterBrush)
            } icon: { active in
                AquaDockIcon(.waterDrop, size: 20, isActive: active)
            }

            Spacer(minLength: 2)

            // 2. Salpicadura
            dockButton(
                id: "watercolorSplatter",
                isActive: isToolActive(.watercolorSplatter),
                help: "Salpicadura · gotas y rocío húmedo",
                accessibilityLabel: "Salpicadura"
            ) {
                model.selectTool(.watercolorSplatter)
            } icon: { active in
                AquaDockIcon(.splatterDrops, size: 20, isActive: active)
            }

            Spacer(minLength: 2)

            // 3. Pincel Plano
            dockButton(
                id: "watercolorFlat",
                isActive: isToolActive(.watercolorFlat),
                help: "Pincel Plano · cincel angular y aristas nítidas",
                accessibilityLabel: "Pincel Plano"
            ) {
                model.selectTool(.watercolorFlat)
            } icon: { active in
                ToolGlyph(tool: .watercolorFlat, size: 19, tint: glyphTint(isActive: active))
            }

            Spacer(minLength: 2)

            // 4. Pincel Redondo
            dockButton(
                id: "watercolorRound",
                isActive: isToolActive(.watercolorRound),
                help: "Pincel Redondo · marta natural de punta equilibrada",
                accessibilityLabel: "Pincel Redondo"
            ) {
                model.selectTool(.watercolorRound)
            } icon: { active in
                ToolGlyph(tool: .watercolorRound, size: 19, tint: glyphTint(isActive: active))
            }

            Spacer(minLength: 2)

            // 5. Delineador
            dockButton(
                id: "watercolorLiner",
                isActive: isToolActive(.watercolorLiner),
                help: "Delineador · rigger fino para detalles botánicos",
                accessibilityLabel: "Delineador"
            ) {
                model.selectTool(.watercolorLiner)
            } icon: { active in
                ToolGlyph(tool: .watercolorLiner, size: 19, tint: glyphTint(isActive: active))
            }

            Spacer(minLength: 2)

            // 6. Esponja Porosa
            dockButton(
                id: "absorbentSponge",
                isActive: isToolActive(.absorbentSponge) || (model.stylusEraserActive && !model.selectedTool.isDryMedia),
                help: "Esponja Porosa · levanta charcos, nubes y luces",
                accessibilityLabel: "Esponja Porosa"
            ) {
                model.selectTool(.absorbentSponge)
            } icon: { active in
                ToolGlyph(tool: .absorbentSponge, size: 19, tint: glyphTint(isActive: active))
            }

            Spacer(minLength: 2)

            // 7. Cuentagotas físico (I)
            dockButton(
                id: "eyedropper",
                isActive: false,
                help: "Cuentagotas físico del lienzo (I)",
                accessibilityLabel: "Cuentagotas físico"
            ) {
                model.requestPhysicalCanvasSample()
            } icon: { _ in
                AquaDockIcon(.eyedropper, size: 20, isActive: false)
            }

            Spacer(minLength: 2)

            // 8. Rociador / Humedecer soporte
            dockButton(
                id: "mistSpray",
                isActive: false,
                help: "Rociador · humedecer todo el soporte",
                accessibilityLabel: "Humedecer todo el soporte"
            ) {
                model.wetEntireSupport()
            } icon: { _ in
                AquaDockIcon(.mistSpray, size: 20, isActive: false)
            }

            Spacer(minLength: 2)

            // 9. Gouache opaco
            dockButton(
                id: "gouacheOpaque",
                isActive: isToolActive(.gouacheOpaque),
                help: "Gouache Cubriente · cuerpo cremoso y mate",
                accessibilityLabel: "Gouache Cubriente"
            ) {
                model.selectTool(.gouacheOpaque)
            } icon: { active in
                AquaDockIcon(.paletteKnife, size: 20, isActive: active)
            }

            Spacer(minLength: 2)

            // 10. Dinámica del útil (with popover & modified indicator dot)
            dynamicsDockButton

            Spacer(minLength: 2)

            // 11. Limpiar capa activa
            dockButton(
                id: "clearBin",
                isActive: false,
                help: "Limpiar capa activa",
                accessibilityLabel: "Limpiar capa activa"
            ) {
                model.clearCanvas()
            } icon: { _ in
                AquaDockIcon(.clearBin, size: 20, isActive: false)
            }
        }
        .padding(.vertical, 12)
        .frame(width: 54)
        .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 20, shadowY: 8)
        .overlay(leadingSkylightCatchlight)
        .opacity(model.isActivelyPainting ? 0.22 : 1.0)
        .allowsHitTesting(!model.isActivelyPainting)
        .animation(LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
    }

    // MARK: - Subviews

    private var dynamicsDockButton: some View {
        let active = model.isBrushDynamicsPopoverOpen || isToolModified
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)

        return dockButton(
            id: "dynamicsSliders",
            isActive: active,
            help: isToolModified
                ? "Dinámica del útil (útil ajustado · clic para afinar o restablecer)"
                : "Dinámica del útil y curva de presión",
            accessibilityLabel: "Dinámica del útil"
        ) {
            model.isBrushDynamicsPopoverOpen.toggle()
        } icon: { isHighlighted in
            ZStack(alignment: .topTrailing) {
                AquaDockIcon(.dynamicsSliders, size: 20, isActive: isHighlighted)
                if isToolModified {
                    Circle()
                        .fill(accentFg)
                        .frame(width: 5.5, height: 5.5)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    colorScheme == .dark ? Color.black.opacity(0.65) : Color.white.opacity(0.95),
                                    lineWidth: 0.8
                                )
                        )
                        .shadow(color: accentFg.opacity(0.55), radius: 2.5)
                        .offset(x: 4, y: -3.5)
                }
            }
        }
        .popover(isPresented: $model.isBrushDynamicsPopoverOpen, arrowEdge: popoverEdge) {
            BrushDynamicsPopoverView(model: model)
        }
    }

    private func dockButton<Icon: View>(
        id: String,
        isActive: Bool,
        help: String,
        accessibilityLabel: String,
        action: @escaping () -> Void,
        @ViewBuilder icon: @escaping (Bool) -> Icon
    ) -> some View {
        let isHovered = hoverState.hoveredID == id

        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            action()
        } label: {
            ZStack {
                if isActive {
                    Circle()
                        .fill(Color.clear)
                        .frame(width: 38, height: 38)
                        .liquidGlassLens(
                            in: Circle(),
                            tint: AtelierPalette.ceruleanWet.opacity(colorScheme == .dark ? 0.34 : 0.26)
                        )
                        .transition(.scale(scale: 0.84).combined(with: .opacity))
                } else if isHovered {
                    Circle()
                        .fill(
                            colorScheme == .dark
                                ? Color.white.opacity(0.10)
                                : Color.white.opacity(0.46)
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    colorScheme == .dark
                                        ? Color.white.opacity(0.20)
                                        : Color.white.opacity(0.85),
                                    lineWidth: 0.75
                                )
                        )
                        .frame(width: 38, height: 38)
                }

                icon(isActive)
            }
            .frame(width: 38, height: 38)
            .contentShape(Circle())
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : LiquidGlassMotion.lensSpring,
                value: isActive
            )
            .animation(.easeOut(duration: 0.12), value: isHovered)
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.91))
        .onHover { hovering in
            if hovering {
                hoverState.hoveredID = id
            } else if hoverState.hoveredID == id {
                hoverState.hoveredID = nil
            }
        }
        .help(help)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    /// Delicate curved leading skylight highlight evoking thick blown crystal glass along the dock edge.
    private var leadingSkylightCatchlight: some View {
        Capsule(style: .continuous)
            .strokeBorder(
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [
                            Color.white.opacity(0.28),
                            Color.white.opacity(0.14),
                            Color.white.opacity(0.05),
                            Color.clear,
                        ]
                        : [
                            Color.white.opacity(0.95),
                            Color.white.opacity(0.62),
                            Color.white.opacity(0.22),
                            Color.clear,
                        ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1.15
            )
            .padding(1)
            .overlay(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [
                                    Color.white.opacity(0.0),
                                    Color.white.opacity(0.12),
                                    Color.white.opacity(0.04),
                                    Color.white.opacity(0.0),
                                ]
                                : [
                                    Color.white.opacity(0.0),
                                    Color.white.opacity(0.42),
                                    Color.white.opacity(0.16),
                                    Color.white.opacity(0.0),
                                ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 3.5)
                    .padding(.vertical, 22)
                    .padding(.leading, 3)
            }
            .clipShape(Capsule(style: .continuous))
            .allowsHitTesting(false)
    }

    // MARK: - Helpers

    private func isToolActive(_ tool: ToolChoice) -> Bool {
        model.selectedTool == tool && !model.stylusEraserActive
    }

    private func glyphTint(isActive: Bool) -> Color {
        if isActive {
            return colorScheme == .dark
                ? Color(.displayP3, red: 0.48, green: 0.82, blue: 1.0, opacity: 1.0)
                : AtelierPalette.ceruleanWet
        }
        return colorScheme == .dark
            ? Color(.displayP3, red: 0.80, green: 0.88, blue: 0.96, opacity: 0.90)
            : Color(.displayP3, red: 0.25, green: 0.37, blue: 0.50, opacity: 0.90)
    }
}
