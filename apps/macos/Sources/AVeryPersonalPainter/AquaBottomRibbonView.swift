import AVeryPersonalPainterCore
import AppKit
import SwiftUI

@MainActor
private final class AquaRibbonHoverState: ObservableObject {
    @Published var hoveredID: String?
}

/// Organic floating horizontal Liquid Glass bottom ribbon (`height: 54 pt`) centered directly beneath
/// the cotton canvas safe area. Houses 3 harmonious clusters:
/// 1. 3 graduated crystal glass size spheres (`S / M / L`) supporting both tap-snap & 1:1 horizontal drag scrub,
/// 2. Water Brush toggle, crystal Water Tumbler rinse (`W`), and Instant Dry (`D`) with live wetness glow,
/// 3. 3 expressive calligraphic stroke quick-switches (Fluid Wash, Dry Texture / Graphite, 18-Tool Gallery `B`).
struct AquaBottomRibbonView: View {
    @Bindable var model: StudioModel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var isScrubbingSize: Bool = false
    @StateObject private var hoverState = AquaRibbonHoverState()

    private let sizeClusterWidth: CGFloat = 108

    var body: some View {
        HStack(spacing: 12) {
            // Left: 3 Graduated Crystal Glass Spheres (11pt, 16pt, 22pt) + 1:1 horizontal scrub
            sizeSpheresCluster

            LiquidGlassDivider(.vertical(height: 24))

            // Center: Water Drop + Crystal Water Tumbler (W) + Instant Dry (D)
            waterAndDryCluster

            LiquidGlassDivider(.vertical(height: 24))

            // Right: 3 Expressive Calligraphic Stroke Icons
            strokeStyleCluster
        }
        .padding(.horizontal, 18)
        .frame(height: 54)
        .liquidGlassOrganicRibbon(interactive: false)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : LiquidGlassMotion.pressSpring, value: isScrubbingSize)
        .opacity(model.isActivelyPainting ? 0.22 : 1.0)
        .allowsHitTesting(!model.isActivelyPainting)
        .animation(LiquidGlassMotion.strokeDim, value: model.isActivelyPainting)
    }

    // MARK: - Left Cluster: 3 Graduated Crystal Glass Size Spheres

    private var sizeSpheresCluster: some View {
        let activeTier = model.activeBrushSizeTier

        return HStack(spacing: 8) {
            sizeSphereCell(tier: 0, diameter: 11, targetWidth: 26, activeTier: activeTier, label: "Tamaño pequeño (S)")
            sizeSphereCell(tier: 1, diameter: 16, targetWidth: 30, activeTier: activeTier, label: "Tamaño medio (M)")
            sizeSphereCell(tier: 2, diameter: 22, targetWidth: 36, activeTier: activeTier, label: "Tamaño grande (L)")
        }
        .frame(width: sizeClusterWidth, height: 38)
        .contentShape(Rectangle())
        .overlay(alignment: .top) {
            if isScrubbingSize {
                scrubSizeBadge
                    .offset(y: -36)
                    .transition(.scale(scale: 0.90).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .updating($isScrubbingSize) { value, state, _ in
                    if abs(value.translation.width) >= 5 {
                        state = true
                    }
                }
                .onChanged { value in
                    guard abs(value.translation.width) >= 5 else { return }
                    let minX: CGFloat = 8
                    let maxX: CGFloat = sizeClusterWidth - 8
                    let fraction = Float(min(max((value.location.x - minX) / max(maxX - minX, 1), 0.0), 1.0))
                    let lo = model.selectedTool.minSize
                    let hi = model.selectedTool.maxSize
                    model.brushSize = lo + (hi - lo) * fraction
                }
                .onEnded { value in
                    guard abs(value.translation.width) < 5 else { return }
                    let tier: Int = if value.location.x < 34 {
                        0
                    } else if value.location.x < 70 {
                        1
                    } else {
                        2
                    }
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    model.selectBrushSizeTier(tier)
                }
        )
        .help("Tamaño del útil (\(Int(model.brushSize.rounded())) px) · clic en S/M/L o arrastra horizontalmente")
        .accessibilityElement(children: .contain)
    }

    private func sizeSphereCell(
        tier: Int,
        diameter: CGFloat,
        targetWidth: CGFloat,
        activeTier: Int,
        label: String
    ) -> some View {
        let isActive = activeTier == tier

        return AquaGlassSizeSphere(diameter: diameter, isActive: isActive)
            .frame(width: targetWidth, height: 38)
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.selectBrushSizeTier(tier)
            }
    }

    private var scrubSizeBadge: some View {
        Text("\(Int(model.brushSize.rounded())) px")
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 10, shadowY: 3)
    }

    // MARK: - Center Cluster: Water Drop, Water Tumbler (W) & Instant Dry (D)

    private var waterAndDryCluster: some View {
        let isWaterBrush = model.selectedTool == .waterBrush && !model.stylusEraserActive
        let isWetActive = model.telemetry.wetStatus == .wetActive
        let isWetPaused = model.telemetry.wetStatus == .wetPaused
        let isWet = isWetActive || isWetPaused

        return HStack(spacing: 6) {
            ribbonIconButton(
                id: "ribbonWaterDrop",
                isActive: isWaterBrush,
                lensTint: AtelierPalette.ceruleanWet.opacity(colorScheme == .dark ? 0.34 : 0.24),
                help: isWaterBrush
                    ? "Volver a \(model.lastWatercolorPaintTool.name)"
                    : "Pincel de agua · alternar con último pincel",
                accessibilityLabel: "Pincel de agua"
            ) {
                model.toggleRoundAndWaterBrush()
            } icon: { active in
                AquaDockIcon(.waterDrop, size: 19, isActive: active)
            }

            ribbonIconButton(
                id: "ribbonWaterTumbler",
                isActive: false,
                lensTint: AtelierPalette.ceruleanWet.opacity(0.24),
                help: "Vaso de agua · enjuagar útil (W)",
                accessibilityLabel: "Vaso de agua"
            ) {
                model.rinseBrush()
            } icon: { _ in
                AquaDockIcon(.waterTumbler, size: 21, isActive: false)
            }

            ribbonIconButton(
                id: "ribbonDry",
                isActive: isWet,
                lensTint: (isWetActive ? AtelierPalette.ceruleanWet : AtelierPalette.amberUnsaved)
                    .opacity(colorScheme == .dark ? 0.28 : 0.18),
                help: "Secar capa al instante (D)",
                accessibilityLabel: "Secar"
            ) {
                model.dryInstantly()
            } icon: { _ in
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "wind")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(
                            isWetActive
                                ? (colorScheme == .dark
                                    ? Color(.displayP3, red: 0.48, green: 0.82, blue: 1.0, opacity: 1.0)
                                    : AtelierPalette.ceruleanWet)
                                : (isWetPaused
                                    ? AtelierPalette.amberUnsaved
                                    : (colorScheme == .dark
                                        ? Color(.displayP3, red: 0.80, green: 0.88, blue: 0.96, opacity: 0.88)
                                        : Color(.displayP3, red: 0.25, green: 0.37, blue: 0.50, opacity: 0.88)))
                        )

                    if isWet {
                        let dotColor = isWetActive ? AtelierPalette.ceruleanWet : AtelierPalette.amberUnsaved
                        ZStack {
                            if isWetActive {
                                Circle()
                                    .fill(dotColor.opacity(0.38))
                                    .frame(width: 9, height: 9)
                            }
                            Circle()
                                .fill(dotColor)
                                .frame(width: 5.5, height: 5.5)
                        }
                        .offset(x: 4.5, y: -4.5)
                    }
                }
            }
        }
    }

    // MARK: - Right Cluster: 3 Expressive Calligraphic Stroke Icons

    private var strokeStyleCluster: some View {
        let isFluidWash = !model.selectedTool.isDryMedia && model.selectedTool != .watercolorDryBristle
        let isDryOrBristle = model.selectedTool.isDryMedia || model.selectedTool == .watercolorDryBristle
        let isGalleryOpen = model.isBrushGalleryOpen

        return HStack(spacing: 6) {
            ribbonIconButton(
                id: "strokeWash",
                width: 38,
                isActive: isFluidWash,
                lensTint: AtelierPalette.ceruleanWet.opacity(colorScheme == .dark ? 0.34 : 0.24),
                help: "Lavado fluido · alternar Mopa y Redondo",
                accessibilityLabel: "Lavado fluido"
            ) {
                model.selectQuickStrokeStyle(0)
            } icon: { active in
                AquaDockIcon(.washCurve, size: 21, isActive: active)
            }

            ribbonIconButton(
                id: "strokeDry",
                width: 38,
                isActive: isDryOrBristle,
                lensTint: AtelierPalette.ceruleanWet.opacity(colorScheme == .dark ? 0.34 : 0.24),
                help: "Textura seca / grafito · alternar Lápiz 2B y Cerda Seca",
                accessibilityLabel: "Textura seca o grafito"
            ) {
                model.selectQuickStrokeStyle(1)
            } icon: { active in
                AquaDockIcon(.dryHatch, size: 21, isActive: active)
            }

            ribbonIconButton(
                id: "strokeGallery",
                width: 38,
                isActive: isGalleryOpen,
                lensTint: AtelierPalette.ceruleanWet.opacity(colorScheme == .dark ? 0.34 : 0.24),
                help: "Galería de 18 útiles (B)",
                accessibilityLabel: "Galería de 18 útiles"
            ) {
                model.selectQuickStrokeStyle(2)
            } icon: { active in
                AquaDockIcon(.expressiveBrush, size: 21, isActive: active)
            }
        }
    }

    // MARK: - Shared Crystal Button Cell

    private func ribbonIconButton<Icon: View>(
        id: String,
        width: CGFloat = 36,
        isActive: Bool,
        lensTint: Color,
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
                    Capsule(style: .continuous)
                        .fill(Color.clear)
                        .frame(width: width, height: 36)
                        .liquidGlassLens(in: Capsule(style: .continuous), tint: lensTint)
                        .transition(.scale(scale: 0.86).combined(with: .opacity))
                } else if isHovered {
                    Capsule(style: .continuous)
                        .fill(
                            colorScheme == .dark
                                ? Color.white.opacity(0.10)
                                : Color.white.opacity(0.45)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    colorScheme == .dark
                                        ? Color.white.opacity(0.20)
                                        : Color.white.opacity(0.84),
                                    lineWidth: 0.75
                                )
                        )
                        .frame(width: width, height: 36)
                }

                icon(isActive)
            }
            .frame(width: width, height: 36)
            .contentShape(Capsule(style: .continuous))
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
}
