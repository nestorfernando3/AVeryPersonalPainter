import AVeryPersonalPainterCore
import SwiftUI

/// Symmetry axes and perspective rays drawn over the sheet. Never part of the artwork.
struct DrawingAidsOverlay: View {
    let model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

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
        let rayColors: [Color] = [
            LiquidGlassTokens.color(.accent, for: colorScheme, contrast: colorSchemeContrast),
            LiquidGlassTokens.color(.destructive, for: colorScheme, contrast: colorSchemeContrast),
            LiquidGlassTokens.color(.success, for: colorScheme, contrast: colorSchemeContrast),
        ]
        let horizonColor = LiquidGlassTokens.Palette.warningAmber(for: colorScheme, contrast: colorSchemeContrast)
        let symmetryColor = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        let pointIndices = Array(aids.vanishingPoints.indices)
        return ZStack {
            ForEach(pointIndices, id: \.self) { index in
                if index < aids.vanishingPoints.count {
                    path(aids.rays(from: index, in: canvas))
                        .stroke(rayColors[index % rayColors.count].opacity(colorScheme == .dark ? 0.36 : 0.30), lineWidth: 0.75)
                }
            }
            if let horizon = aids.horizon(in: canvas) {
                path([horizon]).stroke(horizonColor.opacity(0.80), lineWidth: 1.2)
            }
            path(aids.symmetry.axisLines(in: canvas))
                .stroke(
                    symmetryColor.opacity(0.70),
                    style: StrokeStyle(lineWidth: 1.0, dash: [6, 5])
                )
        }
    }

    private func handles(viewSize: CGSize) -> some View {
        let canvas = model.activeCanvasSize
        let handleAccent = LiquidGlassTokens.Palette.warningAmber(for: colorScheme, contrast: colorSchemeContrast)
        let handleSurface = LiquidGlassTokens.color(.surfaceRaised, for: colorScheme, contrast: colorSchemeContrast)
        let handleInk = LiquidGlassTokens.color(.onSurface, for: colorScheme, contrast: colorSchemeContrast)
        return ZStack(alignment: .bottom) {
            // While the points are being placed the canvas underneath must not receive strokes.
            Color.clear.contentShape(Rectangle()).forwardsCanvasGestures()
            ForEach(Array(aids.vanishingPoints.enumerated()), id: \.offset) { index, normalizedPoint in
                let actual = toScreen(
                    CGPoint(x: normalizedPoint.x * canvas.width, y: normalizedPoint.y * canvas.height),
                    viewSize
                )
                Circle()
                    .fill(handleSurface.opacity(0.94))
                    .overlay(Circle().strokeBorder(handleAccent, lineWidth: 2))
                    .overlay(
                        Text(verbatim: "\(index + 1)")
                            .font(LiquidGlassTokens.Typography.captionSemibold)
                            .monospacedDigit()
                            .foregroundStyle(handleInk)
                    )
                    .frame(width: 24, height: 24)
                    .shadow(color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: 0.8), radius: 5, y: 2)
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
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    Image(systemName: "perspective")
                        .font(LiquidGlassTokens.Typography.iconStandard)
                        .foregroundStyle(handleAccent)
                        .accessibilityHidden(true)

                    Text(aids.perspective.label)
                        .font(LiquidGlassTokens.Typography.labelMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    LiquidGlassDivider(.vertical(height: 18))

                    Button(StudioL10n.string("Listo")) { aids.isEditingPerspective = false }
                        .font(LiquidGlassTokens.Typography.labelSemibold)
                        .liquidGlassNativeButton(prominent: true)
                        .controlSize(.small)
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 16, shadowY: 6)
                .fixedSize()
                Spacer(minLength: 0)
            }
            .padding(.leading, model.camera.safeInsets.left)
            .padding(.trailing, model.camera.safeInsets.right)
            .padding(.bottom, 14)
        }
        .coordinateSpace(.named("drawingAids"))
    }
}
