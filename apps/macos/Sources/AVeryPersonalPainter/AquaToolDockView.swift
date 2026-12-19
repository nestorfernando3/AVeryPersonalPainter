import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Plush floating vertical 3D crystal Liquid Glass tool tube (`width: 60 pt`) positioned along the
/// canvas margin (LEFT by default for right-handed artists, cleanly mirrored to RIGHT for left-handed).
/// Houses 11 large (`27 pt`) glossy 3D aqua-crystal instrument icons matching the AQUA • Atelier studio.
struct AquaToolDockView: View {
    @Bindable var model: StudioModel
    var popoverEdge: Edge = .trailing

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var dockNamespace

    private var isToolModified: Bool {
        model.isToolModifiedFromDefault(model.selectedTool)
    }

    /// Single mutually-exclusive active tool slot ID so the traveling crystal droplet lens
    /// (`matchedGeometryEffect`) glides cleanly without duplicate-ID collisions when the
    /// Brush Dynamics popover is simultaneously open.
    private var activeDockToolID: String? {
        if model.stylusEraserActive {
            return (model.selectedTool.isDryMedia || model.selectedTool.isMasking) ? nil : "absorbentSponge"
        }
        switch model.selectedTool {
        case .waterBrush: return "waterBrush"
        case .watercolorSplatter: return "watercolorSplatter"
        case .watercolorFlat: return "watercolorFlat"
        case .watercolorRound: return "watercolorRound"
        case .watercolorLiner: return "watercolorLiner"
        case .absorbentSponge: return "absorbentSponge"
        case .gouacheOpaque: return "gouacheOpaque"
        default: return nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 1. Pincel de Agua
            dockButton(
                id: "waterBrush",
                isActive: isToolActive(.waterBrush),
                help: StudioL10n.string("Pincel de Agua · rehumedece, funde y crea floraciones"),
                accessibilityLabel: StudioL10n.string("Pincel de Agua")
            ) {
                model.selectTool(.waterBrush)
            } icon: { active in
                AquaDockIcon(.waterDrop, size: 27, isActive: active)
            }

            Spacer(minLength: 2)

            // 2. Salpicadura
            dockButton(
                id: "watercolorSplatter",
                isActive: isToolActive(.watercolorSplatter),
                help: StudioL10n.string("Salpicadura · gotas y rocío húmedo"),
                accessibilityLabel: StudioL10n.string("Salpicadura")
            ) {
                model.selectTool(.watercolorSplatter)
            } icon: { active in
                AquaDockIcon(.splatterDrops, size: 27, isActive: active)
            }

            Spacer(minLength: 2)

            // 3. Pincel Plano
            dockButton(
                id: "watercolorFlat",
                isActive: isToolActive(.watercolorFlat),
                help: StudioL10n.string("Pincel Plano · cincel angular y aristas nítidas"),
                accessibilityLabel: StudioL10n.string("Pincel Plano")
            ) {
                model.selectTool(.watercolorFlat)
            } icon: { active in
                AquaDockIcon(.flatBrush, size: 27, isActive: active)
            }

            Spacer(minLength: 2)

            // 4. Pincel Redondo
            dockButton(
                id: "watercolorRound",
                isActive: isToolActive(.watercolorRound),
                help: StudioL10n.string("Pincel Redondo · marta natural de punta equilibrada"),
                accessibilityLabel: StudioL10n.string("Pincel Redondo")
            ) {
                model.selectTool(.watercolorRound)
            } icon: { active in
                AquaDockIcon(.roundBrush, size: 27, isActive: active)
            }

            Spacer(minLength: 2)

            // 5. Delineador
            dockButton(
                id: "watercolorLiner",
                isActive: isToolActive(.watercolorLiner),
                help: StudioL10n.string("Delineador · rigger fino para detalles botánicos"),
                accessibilityLabel: StudioL10n.string("Delineador")
            ) {
                model.selectTool(.watercolorLiner)
            } icon: { active in
                AquaDockIcon(.linerBrush, size: 27, isActive: active)
            }

            Spacer(minLength: 2)

            // 6. Esponja Porosa
            dockButton(
                id: "absorbentSponge",
                isActive: isToolActive(.absorbentSponge) || (model.stylusEraserActive && !model.selectedTool.isDryMedia && !model.selectedTool.isMasking),
                help: StudioL10n.string("Esponja Porosa · levanta charcos, nubes y luces"),
                accessibilityLabel: StudioL10n.string("Esponja Porosa")
            ) {
                model.selectTool(.absorbentSponge)
            } icon: { active in
                AquaDockIcon(.porousSponge, size: 27, isActive: active)
            }

            Spacer(minLength: 2)

            // 7. Cuentagotas físico (I)
            dockButton(
                id: "eyedropper",
                isActive: false,
                help: StudioL10n.string("Cuentagotas físico del lienzo (I)"),
                accessibilityLabel: StudioL10n.string("Cuentagotas físico")
            ) {
                model.requestPhysicalCanvasSample()
            } icon: { _ in
                AquaDockIcon(.eyedropper, size: 27, isActive: false)
            }

            Spacer(minLength: 2)

            // 8. Rociador / Humedecer soporte
            dockButton(
                id: "mistSpray",
                isActive: false,
                help: StudioL10n.string("Rociador · humedecer todo el soporte"),
                accessibilityLabel: StudioL10n.string("Humedecer todo el soporte")
            ) {
                model.wetEntireSupport()
            } icon: { _ in
                AquaDockIcon(.mistSpray, size: 27, isActive: false)
            }

            Spacer(minLength: 2)

            // 9. Gouache opaco
            dockButton(
                id: "gouacheOpaque",
                isActive: isToolActive(.gouacheOpaque),
                help: StudioL10n.string("Gouache Cubriente · cuerpo cremoso y mate"),
                accessibilityLabel: StudioL10n.string("Gouache Cubriente")
            ) {
                model.selectTool(.gouacheOpaque)
            } icon: { active in
                AquaDockIcon(.paletteKnife, size: 27, isActive: active)
            }

            Spacer(minLength: 2)

            // 10. Dinámica del útil (popover + crisp modified accent dot)
            dynamicsDockButton

            Spacer(minLength: 2)

            // 11. Limpiar capa activa
            dockButton(
                id: "clearBin",
                isActive: false,
                help: StudioL10n.string("Limpiar capa activa"),
                accessibilityLabel: StudioL10n.string("Limpiar capa activa")
            ) {
                model.clearCanvas()
            } icon: { _ in
                AquaDockIcon(.clearBin, size: 27, isActive: false)
            }
        }
        .padding(.vertical, 12)
        .frame(width: 60)
        .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 22, shadowY: 9)
        .overlay(leadingSkylightCatchlight)
        .animation(
            reduceMotion ? nil : LiquidGlassMotion.lensSpring,
            value: activeDockToolID
        )
        .opacity(model.isChromeDimmedForStroke ? 0.22 : 1.0)
        .animation(reduceMotion ? nil : LiquidGlassMotion.strokeDim, value: model.isChromeDimmedForStroke)
    }

    // MARK: - Subviews

    private var dynamicsDockButton: some View {
        let isPopoverOpen = model.isBrushDynamicsPopoverOpen
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)

        return dockButton(
            id: "dynamicsSliders",
            isActive: isPopoverOpen,
            usesMatchedDockLens: false,
            help: isToolModified
                ? StudioL10n.string("Dinámica del útil (útil ajustado · clic para afinar o restablecer)")
                : StudioL10n.string("Dinámica del útil y curva de presión"),
            accessibilityLabel: StudioL10n.string("Dinámica del útil")
        ) {
            if reduceMotion {
                model.isBrushDynamicsPopoverOpen.toggle()
            } else {
                withAnimation(LiquidGlassMotion.morphSpring) {
                    model.isBrushDynamicsPopoverOpen.toggle()
                }
            }
        } icon: { isHighlighted in
            ZStack(alignment: .topTrailing) {
                AquaDockIcon(.dynamicsSliders, size: 27, isActive: isHighlighted)
                if isToolModified {
                    Circle()
                        .fill(accentFg)
                        .frame(width: 6, height: 6)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    colorScheme == .dark ? Color.black.opacity(0.65) : Color.white.opacity(0.95),
                                    lineWidth: 0.85
                                )
                        )
                        .shadow(color: accentFg.opacity(0.55), radius: 2.5)
                        .offset(x: 4.5, y: -3.5)
                }
            }
        }
    }

    private func dockButton<Icon: View>(
        id: String,
        isActive: Bool,
        usesMatchedDockLens: Bool = true,
        help: String,
        accessibilityLabel: String,
        action: @escaping () -> Void,
        @ViewBuilder icon: @escaping (Bool) -> Icon
    ) -> some View {
        AquaDockItemButton(
            isActive: isActive,
            shouldShowMatchedLens: usesMatchedDockLens && activeDockToolID == id,
            shouldShowIndependentLens: !usesMatchedDockLens && isActive,
            usesMatchedDockLens: usesMatchedDockLens,
            dockNamespace: dockNamespace,
            help: help,
            accessibilityLabel: accessibilityLabel,
            action: action,
            icon: icon
        )
    }

    /// Lush curved outer-edge skylight highlight + thick blown-crystal vertical Fresnel bevel along
    /// the 60pt glass tube, cleanly mirrored when the dock sits on the RIGHT edge in Left-Handed mode.
    private var leadingSkylightCatchlight: some View {
        let dockOnRight = popoverEdge == .leading

        return ZStack {
            // Outer-inner sculpted Fresnel crystal rim catching outer studio light & lower icy bounce
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.white.opacity(0.38),
                                Color.white.opacity(0.16),
                                Color.white.opacity(0.06),
                                LiquidGlassTokens.Ramp.cerulean790b.opacity(0.26),
                            ]
                            : [
                                Color.white.opacity(0.99),
                                Color.white.opacity(0.70),
                                Color.white.opacity(0.24),
                                LiquidGlassTokens.Ramp.cerulean840.opacity(0.44),
                            ],
                        startPoint: dockOnRight ? .topTrailing : .topLeading,
                        endPoint: dockOnRight ? .bottomLeading : .bottomTrailing
                    ),
                    lineWidth: 1.35
                )
                .padding(1.2)

            // Glossy curved outer-side specular skylight column running along the blown glass cylinder
            HStack(spacing: 0) {
                if dockOnRight {
                    Spacer(minLength: 0)
                }

                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [
                                    Color.white.opacity(0.0),
                                    Color.white.opacity(0.18),
                                    Color.white.opacity(0.10),
                                    Color.white.opacity(0.04),
                                    Color.white.opacity(0.0),
                                ]
                                : [
                                    Color.white.opacity(0.0),
                                    Color.white.opacity(0.62),
                                    Color.white.opacity(0.36),
                                    Color.white.opacity(0.16),
                                    Color.white.opacity(0.0),
                                ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 4.5)
                    .padding(.vertical, 20)
                    .padding(dockOnRight ? .trailing : .leading, 3.5)

                if !dockOnRight {
                    Spacer(minLength: 0)
                }
            }

            // Delicate top-cap overhead skylight crescent
            VStack(spacing: 0) {
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.22), Color.clear]
                                : [Color.white.opacity(0.82), Color.clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(height: 22)
                    .padding(.horizontal, 6)
                    .padding(.top, 2)

                Spacer(minLength: 0)
            }
        }
        .clipShape(Capsule(style: .continuous))
        .allowsHitTesting(false)
    }

    // MARK: - Helpers

    private func isToolActive(_ tool: ToolChoice) -> Bool {
        model.selectedTool == tool && !model.stylusEraserActive
    }
}

/// Isolated dock button leaf holding its own hover `@State` so moving the pointer across the 11
/// tools only updates the hovered item instead of re-evaluating all sibling `AquaDockIcon` canvases.
fileprivate struct AquaDockItemButton<Icon: View>: View {
    let isActive: Bool
    let shouldShowMatchedLens: Bool
    let shouldShowIndependentLens: Bool
    let usesMatchedDockLens: Bool
    let dockNamespace: Namespace.ID
    let help: String
    let accessibilityLabel: String
    let action: () -> Void
    @ViewBuilder let icon: (Bool) -> Icon

    fileprivate var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            if usesMatchedDockLens && !reduceMotion {
                withAnimation(LiquidGlassMotion.lensSpring) {
                    action()
                }
            } else {
                action()
            }
        } label: {
            ZStack {
                if shouldShowMatchedLens {
                    activeCrystalDropletLens
                        .matchedGeometryEffect(id: "aquaActiveDockLens", in: dockNamespace)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.84).combined(with: .opacity))
                } else if shouldShowIndependentLens {
                    activeCrystalDropletLens
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.84).combined(with: .opacity))
                } else if isHovered {
                    Circle()
                        .fill(
                            colorScheme == .dark
                                ? Color.white.opacity(0.11)
                                : Color.white.opacity(0.48)
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    colorScheme == .dark
                                        ? Color.white.opacity(0.22)
                                        : Color.white.opacity(0.88),
                                    lineWidth: 0.8
                                )
                        )
                        .frame(width: 42, height: 42)
                }

                icon(isActive)
                    .scaleEffect(isHovered && !isActive && !reduceMotion ? 1.06 : 1.0)
                    .animation(
                        reduceMotion ? .none : LiquidGlassMotion.hoverEase,
                        value: isHovered && !isActive
                    )
            }
            .frame(width: 42, height: 42)
            .contentShape(Circle())
            .animation(
                reduceMotion ? nil : LiquidGlassMotion.lensSpring,
                value: shouldShowIndependentLens
            )
            .animation(
                reduceMotion ? nil : LiquidGlassMotion.hoverEase,
                value: isHovered
            )
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.91))
        .onHover { hovering in
            if isHovered != hovering {
                isHovered = hovering
            }
        }
        .help(help)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    /// Lightweight specular crystal droplet highlight inside the glass dock capsule (avoids nested
    /// `.glassEffect` inside `.liquidGlassCapsule`).
    private var activeCrystalDropletLens: some View {
        let dark = colorScheme == .dark
        return Circle()
            .fill(
                RadialGradient(
                    colors: dark
                        ? [
                            Color.white.opacity(0.26),
                            AtelierPalette.ceruleanWet.opacity(0.36),
                            LiquidGlassTokens.aquaCeruleanLight.opacity(0.14),
                        ]
                        : [
                            Color.white.opacity(0.88),
                            LiquidGlassTokens.aquaCeruleanLight.opacity(0.42),
                            AtelierPalette.ceruleanWet.opacity(0.22),
                        ],
                    center: UnitPoint(x: 0.36, y: 0.28),
                    startRadius: 2,
                    endRadius: 24
                )
            )
            .overlay(
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: dark
                                ? [
                                    Color.white.opacity(0.56),
                                    LiquidGlassTokens.aquaCeruleanLight.opacity(0.46),
                                    Color.white.opacity(0.14),
                                ]
                                : [
                                    Color.white.opacity(0.98),
                                    LiquidGlassTokens.aquaCeruleanLight.opacity(0.76),
                                    AtelierPalette.ceruleanWet.opacity(0.36),
                                ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.0
                    )
            )
            .frame(width: 42, height: 42)
            .shadow(
                color: AtelierPalette.ceruleanWet.opacity(dark ? 0.34 : 0.20),
                radius: 5,
                y: 2
            )
    }
}
