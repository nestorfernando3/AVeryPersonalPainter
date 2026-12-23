import AVeryPersonalPainterCore
import SwiftUI

/// Symmetry axes and perspective rays drawn over the sheet. Never part of the artwork.
struct DrawingAidsOverlay: View {
    let model: StudioModel
    @Environment(\.colorScheme) private var colorScheme

    private var aids: DrawingAids { model.drawingAids }

    var body: some View {
        if aids.symmetry != .off || aids.perspective != .off {
            GeometryReader { proxy in
                ZStack {
                    guides(viewSize: proxy.size)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    if aids.isEditingPerspective {
                        handles(viewSize: proxy.size)
                    }
                }
            }
            .ignoresSafeArea()
        }
    }

    private func toScreen(_ point: CGPoint, _ viewSize: CGSize) -> CGPoint {
        model.camera.canvasToScreen(
            canvasPoint: point,
            viewSize: viewSize,
            canvasSize: model.activeCanvasSize
        )
    }

    private func guides(viewSize: CGSize) -> some View {
        let canvas = model.activeCanvasSize
        func path(_ lines: [GuideLine]) -> Path {
            Path { path in
                for line in lines {
                    path.move(to: toScreen(line.start, viewSize))
                    path.addLine(to: toScreen(line.end, viewSize))
                }
            }
        }
        let rayColors: [Color] = [.blue, .red, .green]
        return ZStack {
            ForEach(aids.vanishingPoints.indices, id: \.self) { index in
                path(aids.rays(from: index, in: canvas))
                    .stroke(rayColors[index % rayColors.count].opacity(0.30), lineWidth: 0.7)
            }
            if let horizon = aids.horizon(in: canvas) {
                path([horizon]).stroke(Color.orange.opacity(0.75), lineWidth: 1.2)
            }
            path(aids.symmetry.axisLines(in: canvas))
                .stroke(
                    Color.accentColor.opacity(0.65),
                    style: StrokeStyle(lineWidth: 1.0, dash: [6, 5])
                )
        }
    }

    private func handles(viewSize: CGSize) -> some View {
        let canvas = model.activeCanvasSize
        return ZStack(alignment: .top) {
            // While the points are being placed the canvas underneath must not receive strokes.
            Color.clear.contentShape(Rectangle())
            ForEach(aids.vanishingPoints.indices, id: \.self) { index in
                let actual = toScreen(aids.canvasPosition(of: index, canvas: canvas), viewSize)
                Circle()
                    .fill(.background.opacity(0.85))
                    .overlay(Circle().strokeBorder(Color.orange, lineWidth: 2))
                    .overlay(Text(verbatim: "\(index + 1)").font(.caption2.bold()))
                    .frame(width: 24, height: 24)
                    .contentShape(Circle().inset(by: -8))
                    // A point far outside the window stays reachable at its edge.
                    .position(
                        x: min(max(actual.x, 20), max(viewSize.width - 20, 20)),
                        y: min(max(actual.y, 60), max(viewSize.height - 20, 60))
                    )
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named("drawingAids"))
                            .onChanged { value in
                                aids.moveVanishingPoint(
                                    index,
                                    toCanvas: model.camera.screenToCanvas(
                                        screenPointYDown: value.location,
                                        viewSize: viewSize,
                                        canvasSize: canvas
                                    ),
                                    canvas: canvas
                                )
                            }
                    )
                    .accessibilityLabel(StudioL10n.string("Punto de fuga \(index + 1)"))
            }
            Button(StudioL10n.string("Listo")) { aids.isEditingPerspective = false }
                .buttonStyle(.borderedProminent)
                .padding(.top, 84)
        }
        .coordinateSpace(.named("drawingAids"))
    }
}
