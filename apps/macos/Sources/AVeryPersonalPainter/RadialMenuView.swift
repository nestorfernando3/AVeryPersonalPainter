import AVeryPersonalPainterCore
import AppKit
import SwiftUI

struct RadialMenuItem: Identifiable {
    let id: Int
    let title: String
    let subtitle: String?
    let symbolName: String
    let isHighlighted: Bool
    let isDisabled: Bool
    let action: @MainActor () -> Void
}

/// Lightweight radial quick menu triggered around the cursor by stylus barrel / secondary click:
/// Paleta (P), Últimos 3 útiles, Vaso de agua (W), Secar (D), and Deshacer (⌘Z).
struct RadialMenuView: View {
    let model: StudioModel
    let center: CGPoint
    let containerSize: CGSize

    private let ringRadius: CGFloat = 94

    private var clampedCenter: CGPoint {
        let margin: CGFloat = 136
        let cx = min(max(center.x, margin), max(containerSize.width - margin, margin))
        let cy = min(max(center.y, margin), max(containerSize.height - margin, margin))
        return CGPoint(x: cx, y: cy)
    }

    private var items: [RadialMenuItem] {
        var result: [RadialMenuItem] = [
            RadialMenuItem(
                id: 0,
                title: "Paleta",
                subtitle: "P",
                symbolName: "paintpalette.fill",
                isHighlighted: model.isPaletteOpen,
                isDisabled: false,
                action: { model.togglePalette() }
            ),
            RadialMenuItem(
                id: 1,
                title: "Vaso de agua",
                subtitle: "W",
                symbolName: "drop.fill",
                isHighlighted: false,
                isDisabled: false,
                action: { model.rinseBrush() }
            ),
            RadialMenuItem(
                id: 2,
                title: "Secar",
                subtitle: "D",
                symbolName: "wind",
                isHighlighted: false,
                isDisabled: false,
                action: { model.dryInstantly() }
            ),
            RadialMenuItem(
                id: 3,
                title: "Deshacer",
                subtitle: "⌘Z",
                symbolName: "arrow.uturn.backward",
                isHighlighted: false,
                isDisabled: !model.telemetry.canUndo,
                action: { model.undo() }
            ),
        ]

        let recents = Array(model.recentTools.prefix(3))
        for (offset, tool) in recents.enumerated() {
            result.append(
                RadialMenuItem(
                    id: 4 + offset,
                    title: tool.shortName,
                    subtitle: tool.medium == .graphite ? "Grafito" : "Acuarela",
                    symbolName: tool.symbolName,
                    isHighlighted: model.selectedTool == tool,
                    isDisabled: false,
                    action: { model.selectTool(tool) }
                )
            )
        }
        return result
    }

    var body: some View {
        let origin = clampedCenter
        let menuItems = items

        ZStack {
            // Subtle dismiss backdrop
            Color.black.opacity(0.001)
                .ignoresSafeArea()
                .onTapGesture {
                    dismiss()
                }

            // Translucent outer halo ring
            Circle()
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                .background(Circle().fill(.ultraThinMaterial.opacity(0.45)))
                .frame(width: ringRadius * 2 + 52, height: ringRadius * 2 + 52)
                .position(origin)
                .allowsHitTesting(false)

            // Center dismiss / active recipe hub
            Button {
                dismiss()
            } label: {
                ZStack {
                    Circle()
                        .fill(.regularMaterial)
                        .frame(width: 44, height: 44)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.9)
                        )
                    Circle()
                        .fill(model.activeDisplayRecipeColor)
                        .frame(width: 24, height: 24)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(0.45), lineWidth: 0.8)
                        )
                }
            }
            .buttonStyle(.plain)
            .position(origin)
            .help("Cerrar menú rápido (Esc)")

            // Radial petals
            ForEach(Array(menuItems.enumerated()), id: \.element.id) { idx, item in
                let angle = -Double.pi * 0.5 + (Double(idx) / Double(menuItems.count)) * (Double.pi * 2.0)
                let px = origin.x + cos(angle) * ringRadius
                let py = origin.y + sin(angle) * ringRadius
                let isHovered = model.radialMenu.hoveredIndex == idx

                Button {
                    guard !item.isDisabled else { return }
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    item.action()
                    dismiss()
                } label: {
                    VStack(spacing: 2.5) {
                        Image(systemName: item.symbolName)
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(item.title)
                            .font(.system(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                        if let sub = item.subtitle {
                            Text(sub)
                                .font(.system(size: 8, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 68, height: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(
                                (isHovered || item.isHighlighted)
                                    ? AnyShapeStyle(Color.accentColor.opacity(0.22))
                                    : AnyShapeStyle(.regularMaterial)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(
                                (isHovered || item.isHighlighted)
                                    ? Color.accentColor.opacity(0.75)
                                    : Color.primary.opacity(0.12),
                                lineWidth: (isHovered || item.isHighlighted) ? 1.2 : 0.8
                            )
                    )
                    .foregroundStyle(
                        item.isDisabled
                            ? Color.secondary.opacity(0.45)
                            : ((isHovered || item.isHighlighted) ? Color.accentColor : Color.primary)
                    )
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                    .scaleEffect(isHovered ? 1.06 : 1.0)
                }
                .buttonStyle(.plain)
                .disabled(item.isDisabled)
                .position(x: px, y: py)
                .onHover { inside in
                    if inside {
                        model.radialMenu.hoveredIndex = idx
                    } else if model.radialMenu.hoveredIndex == idx {
                        model.radialMenu.hoveredIndex = nil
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

    /// Resolves which radial petal a drag-release point landed on (used for 1-gesture barrel flicks).
    static func resolvePetalIndex(
        from origin: CGPoint,
        pointer: CGPoint,
        itemCount: Int
    ) -> Int? {
        let dx = pointer.x - origin.x
        let dy = pointer.y - origin.y
        let dist = hypot(dx, dy)
        guard dist >= 34, dist <= 165, itemCount > 0 else { return nil }
        var angle = atan2(dy, dx) + Double.pi * 0.5
        while angle < 0 { angle += Double.pi * 2.0 }
        let sector = (Double.pi * 2.0) / Double(itemCount)
        let idx = Int(((angle + sector * 0.5).truncatingRemainder(dividingBy: Double.pi * 2.0)) / sector)
        return max(0, min(itemCount - 1, idx))
    }

    @MainActor
    static func executeItem(at index: Int, model: StudioModel) {
        let recents = Array(model.recentTools.prefix(3))
        switch index {
        case 0:
            model.togglePalette()
        case 1:
            model.rinseBrush()
        case 2:
            model.dryInstantly()
        case 3:
            if model.telemetry.canUndo {
                model.undo()
            }
        default:
            let toolIdx = index - 4
            if toolIdx >= 0 && toolIdx < recents.count {
                model.selectTool(recents[toolIdx])
            }
        }
    }
}
