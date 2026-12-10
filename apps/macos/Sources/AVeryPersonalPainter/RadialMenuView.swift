import AVeryPersonalPainterCore
import AppKit
import SwiftUI

struct RadialMenuItem: Identifiable {
    let id: Int
    let title: String
    let subtitle: String?
    let symbolName: String
    let toolGlyph: ToolChoice?
    let isHighlighted: Bool
    let isDisabled: Bool
    let action: @MainActor () -> Void
}

/// Fixed 8-sector (45°) muscle-memory Liquid Glass radial quick menu triggered by stylus barrel /
/// secondary click, rendered inside a coalescing `LiquidGlassContainer` with bespoke `ToolGlyph`
/// vectors for the 3 recent tools:
/// 0 (N, -90°): Deshacer · 1 (NE, -45°): Útil reciente 1 · 2 (E, 0°): Vaso / Agua limpia ·
/// 3 (SE, +45°): Útil reciente 2 · 4 (S, +90°): Secar · 5 (SW, +135°): Útil reciente 3 ·
/// 6 (W, 180°): Paleta física · 7 (NW, -135°): Dinámica del útil.
struct RadialMenuView: View {
    let model: StudioModel
    let center: CGPoint
    let containerSize: CGSize

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var radialNamespace

    private let ringRadius: CGFloat = RadialMenuState.defaultRingRadius

    /// Uses the single clamped origin stored by `model.openRadialMenu(at:in:)` (idempotent guard).
    private var resolvedOrigin: CGPoint {
        RadialMenuState.clampedCenter(
            for: center,
            in: containerSize,
            outerRadius: ringRadius,
            margin: RadialMenuState.defaultEdgeMargin
        )
    }

    private var items: [RadialMenuItem] {
        let recents = model.radialRecentTools
        let tool1 = recents[0]
        let tool2 = recents[1]
        let tool3 = recents[2]

        return [
            // 0 (N, -90°): Deshacer
            RadialMenuItem(
                id: 0,
                title: "Deshacer",
                subtitle: "⌘Z",
                symbolName: "arrow.uturn.backward",
                toolGlyph: nil,
                isHighlighted: false,
                isDisabled: !model.telemetry.canUndo,
                action: { model.undo() }
            ),
            // 1 (NE, -45°): Recent tool #1 (strictly distinct from active tool)
            RadialMenuItem(
                id: 1,
                title: tool1.compactChipLabel,
                subtitle: tool1.category.shortLabel,
                symbolName: tool1.symbolName,
                toolGlyph: tool1,
                isHighlighted: false,
                isDisabled: false,
                action: { model.selectTool(tool1) }
            ),
            // 2 (E, 0°): Vaso / Agua limpia
            RadialMenuItem(
                id: 2,
                title: "Vaso",
                subtitle: "W",
                symbolName: "drop.fill",
                toolGlyph: nil,
                isHighlighted: false,
                isDisabled: false,
                action: { model.rinseBrush() }
            ),
            // 3 (SE, +45°): Recent tool #2 (strictly distinct from active tool)
            RadialMenuItem(
                id: 3,
                title: tool2.compactChipLabel,
                subtitle: tool2.category.shortLabel,
                symbolName: tool2.symbolName,
                toolGlyph: tool2,
                isHighlighted: false,
                isDisabled: false,
                action: { model.selectTool(tool2) }
            ),
            // 4 (S, +90°): Secar al instante
            RadialMenuItem(
                id: 4,
                title: "Secar",
                subtitle: "D",
                symbolName: "sun.max.fill",
                toolGlyph: nil,
                isHighlighted: false,
                isDisabled: false,
                action: { model.dryInstantly() }
            ),
            // 5 (SW, +135°): Recent tool #3 (strictly distinct from active tool)
            RadialMenuItem(
                id: 5,
                title: tool3.compactChipLabel,
                subtitle: tool3.category.shortLabel,
                symbolName: tool3.symbolName,
                toolGlyph: tool3,
                isHighlighted: false,
                isDisabled: false,
                action: { model.selectTool(tool3) }
            ),
            // 6 (W, 180°): Paleta física
            RadialMenuItem(
                id: 6,
                title: "Paleta",
                subtitle: "P",
                symbolName: "paintpalette.fill",
                toolGlyph: nil,
                isHighlighted: model.isPaletteOpen,
                isDisabled: false,
                action: { model.togglePalette() }
            ),
            // 7 (NW, -135°): Dinámica del útil
            RadialMenuItem(
                id: 7,
                title: "Dinámica",
                subtitle: "Útil",
                symbolName: "slider.horizontal.3",
                toolGlyph: nil,
                isHighlighted: model.isBrushDynamicsPopoverOpen,
                isDisabled: false,
                action: {
                    if model.isFocusMode {
                        model.isFocusMode = false
                    }
                    model.isBrushDynamicsPopoverOpen.toggle()
                }
            ),
        ]
    }

    var body: some View {
        let origin = resolvedOrigin
        let menuItems = items

        ZStack {
            // Subtle dismiss backdrop
            Color.black.opacity(0.001)
                .ignoresSafeArea()
                .onTapGesture {
                    dismiss()
                }

            // Whisper-delicate optical orbit guide halo (keeps underlying painting completely clear)
            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color.white.opacity(0.22), Color.white.opacity(0.06)]
                            : [Color.white.opacity(0.85), Color.black.opacity(0.09)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
                .frame(width: ringRadius * 2 + 52, height: ringRadius * 2 + 52)
                .position(origin)
                .allowsHitTesting(false)

            // Coalescing Liquid Glass Hub + 8 Muscle-Memory Petals
            LiquidGlassContainer(spacing: 24) {
                ZStack {
                    // Center dismiss / active Display P3 pigment hub
                    // Glass sits strictly behind the pure Display P3 pigment orb so color stays 100 % faithful.
                    Button {
                        dismiss()
                    } label: {
                        Circle()
                            .fill(model.activeDisplayRecipeColor)
                            .frame(width: 24, height: 24)
                            .overlay(
                                Circle()
                                    .fill(
                                        RadialGradient(
                                            colors: [Color.white.opacity(0.32), Color.clear],
                                            center: UnitPoint(x: 0.30, y: 0.25),
                                            startRadius: 1,
                                            endRadius: 12
                                        )
                                    )
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.65), lineWidth: 0.9)
                            )
                            .shadow(color: model.activeDisplayRecipeColor.opacity(0.42), radius: 4, y: 1)
                            .frame(width: 44, height: 44)
                            .background {
                                Circle()
                                    .fill(Color.clear)
                                    .liquidGlassCircle(tone: .regular, interactive: true, shadowRadius: 14, shadowY: 4)
                            }
                    }
                    .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.93))
                    .liquidGlassID("radialHub", in: radialNamespace, transition: .materialize)
                    .position(origin)
                    .help("Cerrar menú rápido (Esc)")

                    // Fixed 8-sector muscle-memory Liquid Glass petals
                    ForEach(menuItems) { item in
                        let angle = RadialMenuState.angleRadians(forSector: item.id)
                        let px = origin.x + cos(angle) * ringRadius
                        let py = origin.y + sin(angle) * ringRadius
                        let isHovered = model.radialMenu.hoveredIndex == item.id
                        let isEmphasized = isHovered || item.isHighlighted
                        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)

                        Button {
                            guard !item.isDisabled else { return }
                            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                            item.action()
                            dismiss()
                        } label: {
                            VStack(spacing: 2) {
                                if let glyphTool = item.toolGlyph {
                                    ToolGlyph(tool: glyphTool, size: 14.5)
                                } else {
                                    Image(systemName: item.symbolName)
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                Text(item.title)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .lineLimit(1)
                                if let sub = item.subtitle {
                                    Text(sub)
                                        .font(.system(size: 7.8, weight: .medium, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(width: 64, height: 47)
                            .foregroundStyle(
                                item.isDisabled
                                    ? Color.secondary.opacity(0.45)
                                    : (isEmphasized ? accentFg : Color.primary)
                            )
                            .liquidGlassPanel(
                                cornerRadius: 14,
                                tone: .regular,
                                tint: isEmphasized ? Color.accentColor.opacity(colorScheme == .dark ? 0.30 : 0.16) : nil,
                                interactive: !item.isDisabled,
                                shadowRadius: isHovered ? 16 : 10,
                                shadowY: isHovered ? 5 : 3
                            )
                            .scaleEffect(isHovered && !reduceMotion ? 1.07 : 1.0)
                            .animation(
                                reduceMotion ? .easeOut(duration: 0.10) : LiquidGlassMotion.pressSpring,
                                value: isHovered
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(item.isDisabled)
                        .liquidGlassID("radialPetal-\(item.id)", in: radialNamespace, transition: .materialize)
                        .position(x: px, y: py)
                        .onHover { inside in
                            if inside {
                                model.radialMenu.hoveredIndex = item.id
                            } else if model.radialMenu.hoveredIndex == item.id {
                                model.radialMenu.hoveredIndex = nil
                            }
                        }
                    }
                }
            }
        }
        .transition(.scale(scale: 0.90).combined(with: .opacity))
    }

    private func dismiss() {
        withAnimation(.easeOut(duration: 0.12)) {
            model.radialMenu.isOpen = false
            model.radialMenu.hoveredIndex = nil
        }
    }

    /// Resolves which of the 8 fixed sectors a drag-release point landed on relative to the clamped center.
    static func resolvePetalIndex(
        from origin: CGPoint,
        pointer: CGPoint
    ) -> Int? {
        RadialMenuState.resolveSectorIndex(from: origin, pointer: pointer)
    }

    @MainActor
    static func executeItem(at index: Int, model: StudioModel) {
        let recents = model.radialRecentTools
        switch index {
        case 0:
            if model.telemetry.canUndo {
                model.undo()
            }
        case 1:
            if recents.indices.contains(0) {
                model.selectTool(recents[0])
            }
        case 2:
            model.rinseBrush()
        case 3:
            if recents.indices.contains(1) {
                model.selectTool(recents[1])
            }
        case 4:
            model.dryInstantly()
        case 5:
            if recents.indices.contains(2) {
                model.selectTool(recents[2])
            }
        case 6:
            model.togglePalette()
        case 7:
            if model.isFocusMode {
                model.isFocusMode = false
            }
            model.isBrushDynamicsPopoverOpen.toggle()
        default:
            break
        }
    }
}
