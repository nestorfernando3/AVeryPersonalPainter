import AVeryPersonalPainterCore
import SwiftUI

/// Handcrafted optical vector silhouettes for all 18 physical instruments in the atelier.
/// Drawn on a normalized `24×24` optical grid using SwiftUI `Canvas` with isolated `.destinationOut`
/// cutouts so every glyph tints cleanly to any `.foregroundStyle` or explicit `tint` in Light & Dark Mode.
struct ToolGlyph: View {
    let tool: ToolChoice
    var size: CGFloat = 18
    var tint: Color? = nil

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Canvas { ctx, canvasSize in
                let side = min(canvasSize.width, canvasSize.height)
                guard side > 0 else { return }
                let scale = side / 24.0
                let offsetX = (canvasSize.width - side) * 0.5
                let offsetY = (canvasSize.height - side) * 0.5

                ctx.drawLayer { layer in
                    layer.translateBy(x: offsetX, y: offsetY)
                    layer.scaleBy(x: scale, y: scale)
                    let shading: GraphicsContext.Shading = tint.map { .color($0) } ?? .foreground
                    drawTool(tool, in: &layer, shading: shading)
                }
            }

            if let badge = graphiteGradeBadge, size >= 11 {
                if let tint {
                    Text(badge)
                        .font(.system(size: max(6.2, size * 0.34), weight: .heavy, design: .rounded))
                        .tracking(-0.3)
                        .foregroundStyle(tint)
                        .offset(x: size * 0.05, y: size * 0.06)
                        .allowsHitTesting(false)
                } else {
                    Text(badge)
                        .font(.system(size: max(6.2, size * 0.34), weight: .heavy, design: .rounded))
                        .tracking(-0.3)
                        .offset(x: size * 0.05, y: size * 0.06)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(tool.name)
    }

    private var graphiteGradeBadge: String? {
        switch tool {
        case .graphite2H: "2H"
        case .graphite2B: "2B"
        case .graphite6B: "6B"
        default: nil
        }
    }

    // MARK: - Exhaustive 18-Tool Vector Dispatch

    private func drawTool(
        _ tool: ToolChoice,
        in ctx: inout GraphicsContext,
        shading: GraphicsContext.Shading
    ) {
        switch tool {
        case .watercolorRound:
            drawWatercolorRound(in: &ctx, shading: shading)
        case .watercolorMop:
            drawWatercolorMop(in: &ctx, shading: shading)
        case .watercolorFlat:
            drawWatercolorFlat(in: &ctx, shading: shading)
        case .watercolorLiner:
            drawWatercolorLiner(in: &ctx, shading: shading)
        case .watercolorFilbert:
            drawWatercolorFilbert(in: &ctx, shading: shading)
        case .watercolorFan:
            drawWatercolorFan(in: &ctx, shading: shading)
        case .watercolorDryBristle:
            drawWatercolorDryBristle(in: &ctx, shading: shading)
        case .watercolorSplatter:
            drawWatercolorSplatter(in: &ctx, shading: shading)
        case .waterBrush:
            drawWaterBrush(in: &ctx, shading: shading)
        case .absorbentSponge:
            drawAbsorbentSponge(in: &ctx, shading: shading)
        case .gouacheOpaque:
            drawGouacheOpaque(in: &ctx, shading: shading)
        case .sumiCalligraphy:
            drawSumiCalligraphy(in: &ctx, shading: shading)
        case .dipPenInk:
            drawDipPenInk(in: &ctx, shading: shading)
        case .graphite2H:
            drawGraphitePencil(in: &ctx, shading: shading, grade: .hard2H)
        case .graphite2B:
            drawGraphitePencil(in: &ctx, shading: shading, grade: .medium2B)
        case .graphite6B:
            drawGraphitePencil(in: &ctx, shading: shading, grade: .soft6B)
        case .willowCharcoal:
            drawWillowCharcoal(in: &ctx, shading: shading)
        case .kneadedEraser:
            drawKneadedEraser(in: &ctx, shading: shading)
        case .maskingFluid:
            drawMaskingFluid(in: &ctx, shading: shading)
        case .maskRemover:
            drawMaskRemover(in: &ctx, shading: shading)
        }
    }

    // MARK: - Shared Axis Helpers

    private func withBrushAxis(
        in ctx: inout GraphicsContext,
        center: CGPoint = CGPoint(x: 12, y: 12),
        degrees: Double = 38,
        draw: (inout GraphicsContext) -> Void
    ) {
        var rotated = ctx
        rotated.translateBy(x: center.x, y: center.y)
        rotated.rotate(by: .degrees(degrees))
        draw(&rotated)
    }

    private func fillSubtle(
        _ path: Path,
        in ctx: inout GraphicsContext,
        shading: GraphicsContext.Shading,
        opacity: Double
    ) {
        var sub = ctx
        sub.opacity *= opacity
        sub.fill(path, with: shading)
    }

    private func strokeSubtle(
        _ path: Path,
        in ctx: inout GraphicsContext,
        shading: GraphicsContext.Shading,
        style: StrokeStyle,
        opacity: Double
    ) {
        var sub = ctx
        sub.opacity *= opacity
        sub.stroke(path, with: shading, style: style)
    }

    private func punchOut(_ path: Path, in ctx: inout GraphicsContext) {
        var eraser = ctx
        eraser.blendMode = .destinationOut
        eraser.fill(path, with: .color(.black))
    }

    private func punchOutStroke(_ path: Path, in ctx: inout GraphicsContext, style: StrokeStyle) {
        var eraser = ctx
        eraser.blendMode = .destinationOut
        eraser.stroke(path, with: .color(.black), style: style)
    }

    // MARK: - 1. Watercolor Round (Kolinsky Sable)

    private func drawWatercolorRound(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        withBrushAxis(in: &ctx, degrees: 38) { c in
            // Classic pointed sable teardrop belly
            var tip = Path()
            tip.move(to: CGPoint(x: 0, y: -12.0))
            tip.addCurve(
                to: CGPoint(x: 3.1, y: -4.2),
                control1: CGPoint(x: 1.5, y: -9.4),
                control2: CGPoint(x: 3.2, y: -6.8)
            )
            tip.addCurve(
                to: CGPoint(x: 2.15, y: -1.1),
                control1: CGPoint(x: 3.0, y: -2.4),
                control2: CGPoint(x: 2.55, y: -1.6)
            )
            tip.addLine(to: CGPoint(x: -2.15, y: -1.1))
            tip.addCurve(
                to: CGPoint(x: -3.1, y: -4.2),
                control1: CGPoint(x: -2.55, y: -1.6),
                control2: CGPoint(x: -3.0, y: -2.4)
            )
            tip.addCurve(
                to: CGPoint(x: 0, y: -12.0),
                control1: CGPoint(x: -3.2, y: -6.8),
                control2: CGPoint(x: -1.5, y: -9.4)
            )
            tip.closeSubpath()
            c.fill(tip, with: shading)

            // Beveled metallic ferrule collar
            let ferrule = Path(
                roundedRect: CGRect(x: -2.35, y: -0.2, width: 4.7, height: 3.2),
                cornerRadius: 0.6
            )
            fillSubtle(ferrule, in: &c, shading: shading, opacity: 0.78)

            // Subtle ferrule crimp ring
            var crimp = Path()
            crimp.move(to: CGPoint(x: -2.4, y: 1.7))
            crimp.addLine(to: CGPoint(x: 2.4, y: 1.7))
            punchOutStroke(crimp, in: &c, style: StrokeStyle(lineWidth: 0.65))

            // Tapered wooden handle stub
            var handle = Path()
            handle.move(to: CGPoint(x: -1.9, y: 3.8))
            handle.addLine(to: CGPoint(x: 1.9, y: 3.8))
            handle.addLine(to: CGPoint(x: 1.25, y: 10.7))
            handle.addQuadCurve(to: CGPoint(x: -1.25, y: 10.7), control: CGPoint(x: 0, y: 11.7))
            handle.closeSubpath()
            fillSubtle(handle, in: &c, shading: shading, opacity: 0.56)
        }
    }

    // MARK: - 2. Watercolor Mop (Squirrel Quill + Wire Binding)

    private func drawWatercolorMop(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        withBrushAxis(in: &ctx, degrees: 38) { c in
            // Plush full teardrop squirrel-hair mop head
            var mop = Path()
            mop.move(to: CGPoint(x: 0, y: -11.9))
            mop.addCurve(
                to: CGPoint(x: 5.2, y: -4.4),
                control1: CGPoint(x: 2.5, y: -10.0),
                control2: CGPoint(x: 5.4, y: -7.5)
            )
            mop.addCurve(
                to: CGPoint(x: 2.6, y: 0.2),
                control1: CGPoint(x: 5.0, y: -1.8),
                control2: CGPoint(x: 3.5, y: -0.3)
            )
            mop.addLine(to: CGPoint(x: -2.6, y: 0.2))
            mop.addCurve(
                to: CGPoint(x: -5.2, y: -4.4),
                control1: CGPoint(x: -3.5, y: -0.3),
                control2: CGPoint(x: -5.0, y: -1.8)
            )
            mop.addCurve(
                to: CGPoint(x: 0, y: -11.9),
                control1: CGPoint(x: -5.4, y: -7.5),
                control2: CGPoint(x: -2.5, y: -10.0)
            )
            mop.closeSubpath()
            c.fill(mop, with: shading)

            // Wire-bound quill neck
            var quill = Path()
            quill.move(to: CGPoint(x: -2.45, y: 0.9))
            quill.addLine(to: CGPoint(x: 2.45, y: 0.9))
            quill.addLine(to: CGPoint(x: 2.0, y: 5.2))
            quill.addLine(to: CGPoint(x: -2.0, y: 5.2))
            quill.closeSubpath()
            fillSubtle(quill, in: &c, shading: shading, opacity: 0.80)

            // 3 unmistakable wire-wrap grooves across the quill collar
            for wireY in [1.9, 3.15, 4.35] as [CGFloat] {
                var wire = Path()
                wire.move(to: CGPoint(x: -2.7, y: wireY - 0.15))
                wire.addLine(to: CGPoint(x: 2.7, y: wireY + 0.15))
                punchOutStroke(wire, in: &c, style: StrokeStyle(lineWidth: 0.62))
            }

            // Wooden handle stub
            var handle = Path()
            handle.move(to: CGPoint(x: -1.7, y: 5.9))
            handle.addLine(to: CGPoint(x: 1.7, y: 5.9))
            handle.addLine(to: CGPoint(x: 1.25, y: 10.9))
            handle.addQuadCurve(to: CGPoint(x: -1.25, y: 10.9), control: CGPoint(x: 0, y: 11.8))
            handle.closeSubpath()
            fillSubtle(handle, in: &c, shading: shading, opacity: 0.54)
        }
    }

    // MARK: - 3. Watercolor Flat (Squared Chisel Wash Brush)

    private func drawWatercolorFlat(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        withBrushAxis(in: &ctx, degrees: 35) { c in
            // Crisp squared chisel bristle block
            var bristles = Path()
            bristles.move(to: CGPoint(x: -4.5, y: -10.8))
            bristles.addLine(to: CGPoint(x: 4.5, y: -10.8))
            bristles.addLine(to: CGPoint(x: 4.05, y: -1.6))
            bristles.addLine(to: CGPoint(x: -4.05, y: -1.6))
            bristles.closeSubpath()
            c.fill(bristles, with: shading)

            // Crisp micro-bristle sheen lines from top chisel edge
            for xPos in [-1.6, 1.6] as [CGFloat] {
                var groove = Path()
                groove.move(to: CGPoint(x: xPos, y: -11.0))
                groove.addLine(to: CGPoint(x: xPos * 0.92, y: -5.4))
                punchOutStroke(groove, in: &c, style: StrokeStyle(lineWidth: 0.62, lineCap: .round))
            }

            // Rectangular ferrule
            let ferrule = Path(
                roundedRect: CGRect(x: -4.2, y: -0.7, width: 8.4, height: 3.4),
                cornerRadius: 0.6
            )
            fillSubtle(ferrule, in: &c, shading: shading, opacity: 0.78)

            // Tapered flat handle
            var handle = Path()
            handle.move(to: CGPoint(x: -3.1, y: 3.5))
            handle.addLine(to: CGPoint(x: 3.1, y: 3.5))
            handle.addLine(to: CGPoint(x: 1.75, y: 10.8))
            handle.addQuadCurve(to: CGPoint(x: -1.75, y: 10.8), control: CGPoint(x: 0, y: 11.7))
            handle.closeSubpath()
            fillSubtle(handle, in: &c, shading: shading, opacity: 0.54)
        }
    }

    // MARK: - 4. Watercolor Liner / Rigger (Slender Extra-Long Script Tip)

    private func drawWatercolorLiner(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        withBrushAxis(in: &ctx, degrees: 38) { c in
            // Extra-long slender tapered script-liner tuft
            var hair = Path()
            hair.move(to: CGPoint(x: 0.15, y: -12.6))
            hair.addCurve(
                to: CGPoint(x: 1.55, y: 0.9),
                control1: CGPoint(x: 1.0, y: -8.2),
                control2: CGPoint(x: 1.85, y: -3.0)
            )
            hair.addLine(to: CGPoint(x: -1.55, y: 0.9))
            hair.addCurve(
                to: CGPoint(x: 0.15, y: -12.6),
                control1: CGPoint(x: -1.85, y: -3.0),
                control2: CGPoint(x: -0.85, y: -8.2)
            )
            hair.closeSubpath()
            c.fill(hair, with: shading)

            // Narrow slim ferrule
            let ferrule = Path(
                roundedRect: CGRect(x: -1.75, y: 1.75, width: 3.5, height: 3.0),
                cornerRadius: 0.5
            )
            fillSubtle(ferrule, in: &c, shading: shading, opacity: 0.78)

            // Slender shaft
            var shaft = Path()
            shaft.move(to: CGPoint(x: -1.35, y: 5.5))
            shaft.addLine(to: CGPoint(x: 1.35, y: 5.5))
            shaft.addLine(to: CGPoint(x: 0.95, y: 11.1))
            shaft.addQuadCurve(to: CGPoint(x: -0.95, y: 11.1), control: CGPoint(x: 0, y: 11.9))
            shaft.closeSubpath()
            fillSubtle(shaft, in: &c, shading: shading, opacity: 0.56)
        }
    }

    // MARK: - 5. Watercolor Filbert (Almond-Rounded Oval Tip)

    private func drawWatercolorFilbert(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        withBrushAxis(in: &ctx, degrees: 36) { c in
            // Smooth almond-rounded filbert dome
            var head = Path()
            head.move(to: CGPoint(x: -3.4, y: -1.3))
            head.addCurve(
                to: CGPoint(x: 0, y: -11.3),
                control1: CGPoint(x: -4.2, y: -6.4),
                control2: CGPoint(x: -2.8, y: -11.3)
            )
            head.addCurve(
                to: CGPoint(x: 3.4, y: -1.3),
                control1: CGPoint(x: 2.8, y: -11.3),
                control2: CGPoint(x: 4.2, y: -6.4)
            )
            head.closeSubpath()
            c.fill(head, with: shading)

            // Flat oval ferrule
            let ferrule = Path(
                roundedRect: CGRect(x: -3.55, y: -0.4, width: 7.1, height: 3.2),
                cornerRadius: 0.65
            )
            fillSubtle(ferrule, in: &c, shading: shading, opacity: 0.78)

            // Handle
            var handle = Path()
            handle.move(to: CGPoint(x: -2.6, y: 3.6))
            handle.addLine(to: CGPoint(x: 2.6, y: 3.6))
            handle.addLine(to: CGPoint(x: 1.55, y: 10.8))
            handle.addQuadCurve(to: CGPoint(x: -1.55, y: 10.8), control: CGPoint(x: 0, y: 11.7))
            handle.closeSubpath()
            fillSubtle(handle, in: &c, shading: shading, opacity: 0.54)
        }
    }

    // MARK: - 6. Watercolor Fan (Gracefully Splayed Fan Bristles)

    private func drawWatercolorFan(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        withBrushAxis(in: &ctx, center: CGPoint(x: 12, y: 13.4), degrees: 6) { c in
            // Outer splayed fan crown spanning -58° to +58°
            let origin = CGPoint(x: 0, y: 1.0)
            let fanRadius: CGFloat = 11.3
            let startDeg: Double = -58
            let endDeg: Double = 58
            var fan = Path()
            fan.move(to: CGPoint(x: -2.2, y: 1.0))
            fan.addArc(
                center: origin,
                radius: fanRadius,
                startAngle: .degrees(startDeg - 90),
                endAngle: .degrees(endDeg - 90),
                clockwise: false
            )
            fan.addLine(to: CGPoint(x: 2.2, y: 1.0))
            fan.closeSubpath()
            c.fill(fan, with: shading)

            // Punch crisp radiating bristle splay gaps from the outer arc inward
            for deg in [-36.0, -18.0, 0.0, 18.0, 36.0] {
                let rad = (deg - 90.0) * .pi / 180.0
                let innerR: CGFloat = 4.6
                let outerR: CGFloat = fanRadius + 1.2
                var gap = Path()
                gap.move(to: CGPoint(x: origin.x + cos(rad) * innerR, y: origin.y + sin(rad) * innerR))
                gap.addLine(to: CGPoint(x: origin.x + cos(rad) * outerR, y: origin.y + sin(rad) * outerR))
                punchOutStroke(gap, in: &c, style: StrokeStyle(lineWidth: 0.92, lineCap: .round))
            }

            // Narrow pinched ferrule
            var ferrule = Path()
            ferrule.move(to: CGPoint(x: -2.5, y: 1.85))
            ferrule.addLine(to: CGPoint(x: 2.5, y: 1.85))
            ferrule.addLine(to: CGPoint(x: 1.65, y: 5.0))
            ferrule.addLine(to: CGPoint(x: -1.65, y: 5.0))
            ferrule.closeSubpath()
            fillSubtle(ferrule, in: &c, shading: shading, opacity: 0.80)

            // Slender handle base
            var handle = Path()
            handle.move(to: CGPoint(x: -1.35, y: 5.75))
            handle.addLine(to: CGPoint(x: 1.35, y: 5.75))
            handle.addLine(to: CGPoint(x: 1.05, y: 9.2))
            handle.addQuadCurve(to: CGPoint(x: -1.05, y: 9.2), control: CGPoint(x: 0, y: 10.0))
            handle.closeSubpath()
            fillSubtle(handle, in: &c, shading: shading, opacity: 0.56)
        }
    }

    // MARK: - 7. Watercolor Dry Bristle (Split / Notched Hog-Bristle Tuft)

    private func drawWatercolorDryBristle(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        withBrushAxis(in: &ctx, degrees: 35) { c in
            // Splayed hog-bristle tuft with distinct jagged split gaps at tip
            var tuft = Path()
            tuft.move(to: CGPoint(x: -3.5, y: -1.2))
            tuft.addLine(to: CGPoint(x: -4.9, y: -9.8))
            tuft.addLine(to: CGPoint(x: -3.4, y: -10.5))
            // Gap 1
            tuft.addLine(to: CGPoint(x: -2.35, y: -5.8))
            tuft.addLine(to: CGPoint(x: -1.45, y: -11.5))
            tuft.addLine(to: CGPoint(x: -0.15, y: -11.3))
            // Gap 2
            tuft.addLine(to: CGPoint(x: 0.45, y: -5.4))
            tuft.addLine(to: CGPoint(x: 1.55, y: -11.1))
            tuft.addLine(to: CGPoint(x: 2.8, y: -10.6))
            // Gap 3
            tuft.addLine(to: CGPoint(x: 2.65, y: -6.3))
            tuft.addLine(to: CGPoint(x: 4.7, y: -9.4))
            tuft.addLine(to: CGPoint(x: 3.5, y: -1.2))
            tuft.closeSubpath()
            c.fill(tuft, with: shading)

            // Sturdy crimped ferrule
            let ferrule = Path(
                roundedRect: CGRect(x: -3.7, y: -0.35, width: 7.4, height: 3.3),
                cornerRadius: 0.6
            )
            fillSubtle(ferrule, in: &c, shading: shading, opacity: 0.78)

            var crimp = Path()
            crimp.move(to: CGPoint(x: -3.8, y: 1.4))
            crimp.addLine(to: CGPoint(x: 3.8, y: 1.4))
            punchOutStroke(crimp, in: &c, style: StrokeStyle(lineWidth: 0.65))

            // Handle
            var handle = Path()
            handle.move(to: CGPoint(x: -2.7, y: 3.7))
            handle.addLine(to: CGPoint(x: 2.7, y: 3.7))
            handle.addLine(to: CGPoint(x: 1.6, y: 10.8))
            handle.addQuadCurve(to: CGPoint(x: -1.6, y: 10.8), control: CGPoint(x: 0, y: 11.7))
            handle.closeSubpath()
            fillSubtle(handle, in: &c, shading: shading, opacity: 0.54)
        }
    }

    // MARK: - 8. Watercolor Splatter (Brush Flick + Graduated Droplets)

    private func drawWatercolorSplatter(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        // Lower-left flicking brush corner
        withBrushAxis(in: &ctx, center: CGPoint(x: 6.4, y: 17.6), degrees: 44) { c in
            var flickTip = Path()
            flickTip.move(to: CGPoint(x: 0.4, y: -6.6))
            flickTip.addCurve(
                to: CGPoint(x: 2.4, y: -0.8),
                control1: CGPoint(x: 1.9, y: -4.8),
                control2: CGPoint(x: 2.6, y: -2.4)
            )
            flickTip.addLine(to: CGPoint(x: -2.1, y: -0.8))
            flickTip.addCurve(
                to: CGPoint(x: 0.4, y: -6.6),
                control1: CGPoint(x: -2.3, y: -2.8),
                control2: CGPoint(x: -1.0, y: -5.2)
            )
            flickTip.closeSubpath()
            c.fill(flickTip, with: shading)

            let ferrule = Path(roundedRect: CGRect(x: -2.15, y: 0.1, width: 4.3, height: 2.4), cornerRadius: 0.5)
            fillSubtle(ferrule, in: &c, shading: shading, opacity: 0.72)

            var stub = Path()
            stub.move(to: CGPoint(x: -1.7, y: 3.2))
            stub.addLine(to: CGPoint(x: 1.7, y: 3.2))
            stub.addLine(to: CGPoint(x: 1.35, y: 6.8))
            stub.addLine(to: CGPoint(x: -1.35, y: 6.8))
            stub.closeSubpath()
            fillSubtle(stub, in: &c, shading: shading, opacity: 0.50)
        }

        // Dynamic flick trajectory whisper
        var arc = Path()
        arc.move(to: CGPoint(x: 9.8, y: 10.2))
        arc.addQuadCurve(to: CGPoint(x: 14.5, y: 13.6), control: CGPoint(x: 13.2, y: 10.8))
        strokeSubtle(
            arc,
            in: &ctx,
            shading: shading,
            style: StrokeStyle(lineWidth: 0.85, lineCap: .round, dash: [1.6, 1.8]),
            opacity: 0.48
        )

        // 4 organic graduated watercolor droplets flying outward
        // Primary teardrop splat
        var bigDrop = Path()
        bigDrop.move(to: CGPoint(x: 11.7, y: 9.7))
        bigDrop.addCurve(
            to: CGPoint(x: 16.4, y: 6.0),
            control1: CGPoint(x: 12.6, y: 7.4),
            control2: CGPoint(x: 14.8, y: 5.5)
        )
        bigDrop.addCurve(
            to: CGPoint(x: 15.2, y: 10.6),
            control1: CGPoint(x: 17.5, y: 6.6),
            control2: CGPoint(x: 17.0, y: 9.6)
        )
        bigDrop.addCurve(
            to: CGPoint(x: 11.7, y: 9.7),
            control1: CGPoint(x: 13.8, y: 11.2),
            control2: CGPoint(x: 11.6, y: 10.4)
        )
        bigDrop.closeSubpath()
        ctx.fill(bigDrop, with: shading)

        // Secondary medium droplets + fine spray mist
        let drops: [(CGFloat, CGFloat, CGFloat, Double)] = [
            (19.6, 4.6, 1.85, 0.96),
            (19.0, 12.2, 1.55, 0.88),
            (11.4, 4.0, 1.25, 0.80),
            (21.4, 8.8, 0.95, 0.72),
        ]
        for (cx, cy, r, op) in drops {
            let ellipse = Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            fillSubtle(ellipse, in: &ctx, shading: shading, opacity: op)
        }
    }

    // MARK: - 9. Water Brush (Translucent Barrel + Tip Droplet)

    private func drawWaterBrush(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        withBrushAxis(in: &ctx, degrees: 38) { c in
            // Glistening teardrop water droplet suspended off the nylon tip
            var drop = Path()
            drop.move(to: CGPoint(x: 0, y: -12.6))
            drop.addCurve(
                to: CGPoint(x: 1.65, y: -10.1),
                control1: CGPoint(x: 1.0, y: -11.4),
                control2: CGPoint(x: 1.7, y: -10.7)
            )
            drop.addArc(
                center: CGPoint(x: 0, y: -10.1),
                radius: 1.65,
                startAngle: .degrees(0),
                endAngle: .degrees(180),
                clockwise: false
            )
            drop.addCurve(
                to: CGPoint(x: 0, y: -12.6),
                control1: CGPoint(x: -1.7, y: -10.7),
                control2: CGPoint(x: -1.0, y: -11.4)
            )
            drop.closeSubpath()
            c.fill(drop, with: shading)

            // Crisp pinpoint specular highlight on droplet
            punchOut(Path(ellipseIn: CGRect(x: -0.85, y: -10.55, width: 0.7, height: 0.7)), in: &c)

            // Tapered nylon brush tip
            var tip = Path()
            tip.move(to: CGPoint(x: 0, y: -8.0))
            tip.addCurve(
                to: CGPoint(x: 1.8, y: -3.2),
                control1: CGPoint(x: 1.1, y: -6.2),
                control2: CGPoint(x: 1.85, y: -4.5)
            )
            tip.addLine(to: CGPoint(x: -1.8, y: -3.2))
            tip.addCurve(
                to: CGPoint(x: 0, y: -8.0),
                control1: CGPoint(x: -1.85, y: -4.5),
                control2: CGPoint(x: -1.1, y: -6.2)
            )
            tip.closeSubpath()
            c.fill(tip, with: shading)

            // Screw collar
            let collar = Path(roundedRect: CGRect(x: -2.4, y: -2.55, width: 4.8, height: 1.9), cornerRadius: 0.55)
            fillSubtle(collar, in: &c, shading: shading, opacity: 0.85)

            // Translucent water reservoir barrel
            let barrelRect = CGRect(x: -2.75, y: 0.1, width: 5.5, height: 10.9)
            let barrelPath = Path(roundedRect: barrelRect, cornerRadius: 2.1)

            // Inner water level inside the translucent tube
            var waterLevel = Path()
            waterLevel.move(to: CGPoint(x: -2.0, y: 4.3))
            waterLevel.addQuadCurve(to: CGPoint(x: 2.0, y: 4.3), control: CGPoint(x: 0, y: 5.1))
            waterLevel.addLine(to: CGPoint(x: 2.0, y: 9.0))
            waterLevel.addQuadCurve(to: CGPoint(x: -2.0, y: 9.0), control: CGPoint(x: 0, y: 10.6))
            waterLevel.closeSubpath()
            fillSubtle(waterLevel, in: &c, shading: shading, opacity: 0.36)

            // Clean barrel outline
            c.stroke(barrelPath, with: shading, style: StrokeStyle(lineWidth: 1.35))
        }
    }

    // MARK: - 10. Absorbent Sponge (Organic Mediterranean Sea Sponge)

    private func drawAbsorbentSponge(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        // Organic asymmetric natural sea-sponge contour
        var sponge = Path()
        sponge.move(to: CGPoint(x: 5.2, y: 7.4))
        sponge.addCurve(
            to: CGPoint(x: 13.8, y: 4.2),
            control1: CGPoint(x: 6.6, y: 4.0),
            control2: CGPoint(x: 10.8, y: 3.4)
        )
        sponge.addCurve(
            to: CGPoint(x: 20.6, y: 9.8),
            control1: CGPoint(x: 17.4, y: 4.8),
            control2: CGPoint(x: 20.6, y: 6.6)
        )
        sponge.addCurve(
            to: CGPoint(x: 18.8, y: 18.2),
            control1: CGPoint(x: 21.4, y: 13.2),
            control2: CGPoint(x: 20.8, y: 16.4)
        )
        sponge.addCurve(
            to: CGPoint(x: 9.2, y: 19.8),
            control1: CGPoint(x: 16.2, y: 20.2),
            control2: CGPoint(x: 12.4, y: 20.4)
        )
        sponge.addCurve(
            to: CGPoint(x: 3.4, y: 14.4),
            control1: CGPoint(x: 5.6, y: 19.2),
            control2: CGPoint(x: 3.0, y: 17.4)
        )
        sponge.addCurve(
            to: CGPoint(x: 5.2, y: 7.4),
            control1: CGPoint(x: 3.0, y: 11.4),
            control2: CGPoint(x: 4.0, y: 9.4)
        )
        sponge.closeSubpath()
        ctx.fill(sponge, with: shading)

        // Natural varied recessed sponge pores punched cleanly
        let pores: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (9.2, 8.6, 2.7, 2.3),
            (15.4, 9.2, 2.2, 2.0),
            (12.2, 13.4, 3.1, 2.5),
            (7.2, 14.4, 2.0, 1.8),
            (16.6, 14.8, 2.2, 2.0),
            (12.6, 6.8, 1.35, 1.35),
        ]
        for (cx, cy, w, h) in pores {
            punchOut(Path(ellipseIn: CGRect(x: cx - w * 0.5, y: cy - h * 0.5, width: w, height: h)), in: &ctx)
        }
    }

    // MARK: - 11. Gouache Opaque (Sturdy Bright Brush + Creamy Paint Bead)

    private func drawGouacheOpaque(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        withBrushAxis(in: &ctx, degrees: 36) { c in
            // Lower bristle body
            var belly = Path()
            belly.move(to: CGPoint(x: -3.5, y: -0.4))
            belly.addLine(to: CGPoint(x: -3.8, y: -5.8))
            belly.addLine(to: CGPoint(x: 3.8, y: -5.8))
            belly.addLine(to: CGPoint(x: 3.5, y: -0.4))
            belly.closeSubpath()
            fillSubtle(belly, in: &c, shading: shading, opacity: 0.62)

            // Lush creamy opaque gouache bead loaded on the tip
            var bead = Path()
            bead.move(to: CGPoint(x: -4.2, y: -5.5))
            bead.addCurve(
                to: CGPoint(x: 0, y: -11.7),
                control1: CGPoint(x: -4.7, y: -9.2),
                control2: CGPoint(x: -2.8, y: -11.7)
            )
            bead.addCurve(
                to: CGPoint(x: 4.2, y: -5.5),
                control1: CGPoint(x: 2.8, y: -11.7),
                control2: CGPoint(x: 4.7, y: -9.2)
            )
            bead.addCurve(
                to: CGPoint(x: 0.6, y: -4.3),
                control1: CGPoint(x: 3.8, y: -4.0),
                control2: CGPoint(x: 2.2, y: -3.9)
            )
            bead.addCurve(
                to: CGPoint(x: -4.2, y: -5.5),
                control1: CGPoint(x: -1.4, y: -4.7),
                control2: CGPoint(x: -3.8, y: -4.0)
            )
            bead.closeSubpath()
            c.fill(bead, with: shading)

            // Creamy impasto highlight crescent punched into upper-left of paint bead
            var sheen = Path()
            sheen.move(to: CGPoint(x: -2.0, y: -7.4))
            sheen.addQuadCurve(to: CGPoint(x: -0.4, y: -9.6), control: CGPoint(x: -2.0, y: -9.2))
            punchOutStroke(sheen, in: &c, style: StrokeStyle(lineWidth: 0.95, lineCap: .round))

            // Sturdy bright ferrule
            let ferrule = Path(
                roundedRect: CGRect(x: -3.6, y: 0.45, width: 7.2, height: 3.2),
                cornerRadius: 0.65
            )
            fillSubtle(ferrule, in: &c, shading: shading, opacity: 0.82)

            // Substantial handle
            var handle = Path()
            handle.move(to: CGPoint(x: -2.55, y: 4.4))
            handle.addLine(to: CGPoint(x: 2.55, y: 4.4))
            handle.addLine(to: CGPoint(x: 1.85, y: 10.9))
            handle.addQuadCurve(to: CGPoint(x: -1.85, y: 10.9), control: CGPoint(x: 0, y: 11.7))
            handle.closeSubpath()
            fillSubtle(handle, in: &c, shading: shading, opacity: 0.56)
        }
    }

    // MARK: - 12. Sumi Calligraphy (Bamboo Shaft with Nodes + Pointed Belly Tuft)

    private func drawSumiCalligraphy(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        withBrushAxis(in: &ctx, degrees: 38) { c in
            // Sinuous pointed calligraphy belly tuft
            var tuft = Path()
            tuft.move(to: CGPoint(x: 0.5, y: -12.1))
            tuft.addCurve(
                to: CGPoint(x: 3.4, y: -4.2),
                control1: CGPoint(x: 2.3, y: -9.5),
                control2: CGPoint(x: 3.7, y: -6.8)
            )
            tuft.addCurve(
                to: CGPoint(x: 1.95, y: -0.7),
                control1: CGPoint(x: 3.1, y: -2.2),
                control2: CGPoint(x: 2.45, y: -1.2)
            )
            tuft.addLine(to: CGPoint(x: -1.95, y: -0.7))
            tuft.addCurve(
                to: CGPoint(x: -3.2, y: -4.4),
                control1: CGPoint(x: -2.45, y: -1.2),
                control2: CGPoint(x: -3.2, y: -2.4)
            )
            tuft.addCurve(
                to: CGPoint(x: 0.5, y: -12.1),
                control1: CGPoint(x: -3.2, y: -7.4),
                control2: CGPoint(x: -1.1, y: -9.8)
            )
            tuft.closeSubpath()
            c.fill(tuft, with: shading)

            // Segmented bamboo shaft
            let shaft = Path(roundedRect: CGRect(x: -1.9, y: 0.1, width: 3.8, height: 11.1), cornerRadius: 0.9)
            fillSubtle(shaft, in: &c, shading: shading, opacity: 0.66)

            // Characteristic raised bamboo node rings
            for nodeY in [3.1, 7.6] as [CGFloat] {
                let ring = Path(
                    roundedRect: CGRect(x: -2.55, y: nodeY - 0.65, width: 5.1, height: 1.3),
                    cornerRadius: 0.55
                )
                c.fill(ring, with: shading)

                var seam = Path()
                seam.move(to: CGPoint(x: -2.6, y: nodeY))
                seam.addLine(to: CGPoint(x: 2.6, y: nodeY))
                punchOutStroke(seam, in: &c, style: StrokeStyle(lineWidth: 0.45))
            }
        }
    }

    // MARK: - 13. Dip Pen Ink (Split-Tine Steel Nib + Breather Hole)

    private func drawDipPenInk(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        withBrushAxis(in: &ctx, degrees: 38) { c in
            // Classic steel fountain/dip pen nib body
            var nib = Path()
            nib.move(to: CGPoint(x: 0, y: -12.2))
            nib.addCurve(
                to: CGPoint(x: 4.5, y: -2.0),
                control1: CGPoint(x: 1.6, y: -8.8),
                control2: CGPoint(x: 4.5, y: -5.4)
            )
            nib.addCurve(
                to: CGPoint(x: 2.75, y: 3.5),
                control1: CGPoint(x: 4.4, y: 0.4),
                control2: CGPoint(x: 3.1, y: 1.4)
            )
            nib.addLine(to: CGPoint(x: -2.75, y: 3.5))
            nib.addCurve(
                to: CGPoint(x: -4.5, y: -2.0),
                control1: CGPoint(x: -3.1, y: 1.4),
                control2: CGPoint(x: -4.4, y: 0.4)
            )
            nib.addCurve(
                to: CGPoint(x: 0, y: -12.2),
                control1: CGPoint(x: -4.5, y: -5.4),
                control2: CGPoint(x: -1.6, y: -8.8)
            )
            nib.closeSubpath()
            c.fill(nib, with: shading)

            // Punched central circular breather hole
            punchOut(Path(ellipseIn: CGRect(x: -1.4, y: -4.8, width: 2.8, height: 2.8)), in: &c)

            // Crisp split-tine vertical ink slit from breather hole to apex
            var slit = Path()
            slit.move(to: CGPoint(x: 0, y: -4.2))
            slit.addLine(to: CGPoint(x: 0, y: -12.2))
            punchOutStroke(slit, in: &c, style: StrokeStyle(lineWidth: 0.85, lineCap: .butt))

            // Nib holder collar base
            let holder = Path(
                roundedRect: CGRect(x: -3.0, y: 4.5, width: 6.0, height: 5.8),
                cornerRadius: 1.1
            )
            fillSubtle(holder, in: &c, shading: shading, opacity: 0.60)
        }
    }

    // MARK: - 14–16. Graphite Pencils (2H / 2B / 6B Hexagonal Silhouette)

    private enum GraphiteGrade {
        case hard2H
        case medium2B
        case soft6B
    }

    private func drawGraphitePencil(
        in ctx: inout GraphicsContext,
        shading: GraphicsContext.Shading,
        grade: GraphiteGrade
    ) {
        // Positioned in upper-left/diagonal so the bottom-right corner badge (2H / 2B / 6B) has clean air
        withBrushAxis(in: &ctx, center: CGPoint(x: 9.8, y: 10.0), degrees: -135) { c in
            // Hexagonal wooden barrel (`y: -3.0 ... +6.8`, tip pointing toward `-y` = bottom-left)
            let barrel = Path(roundedRect: CGRect(x: -2.45, y: -3.0, width: 4.9, height: 9.2), cornerRadius: 0.5)
            fillSubtle(barrel, in: &c, shading: shading, opacity: 0.82)

            // Two crisp hexagonal wood facets along the barrel
            for facetX in [-0.85, 0.85] as [CGFloat] {
                var facet = Path()
                facet.move(to: CGPoint(x: facetX, y: -2.8))
                facet.addLine(to: CGPoint(x: facetX, y: 6.0))
                punchOutStroke(facet, in: &c, style: StrokeStyle(lineWidth: 0.52))
            }

            // Metal ferrule & flat cap at top-right butt
            let cap = Path(roundedRect: CGRect(x: -2.45, y: 6.95, width: 4.9, height: 2.4), cornerRadius: 0.9)
            fillSubtle(cap, in: &c, shading: shading, opacity: 0.52)

            // Sharpened wooden cone collar
            var woodCone = Path()
            woodCone.move(to: CGPoint(x: -2.4, y: -3.4))
            woodCone.addLine(to: CGPoint(x: 2.4, y: -3.4))
            woodCone.addLine(to: CGPoint(x: 0, y: -9.8))
            woodCone.closeSubpath()
            fillSubtle(woodCone, in: &c, shading: shading, opacity: 0.36)

            // Crisp contour around wooden cone
            strokeSubtle(
                woodCone,
                in: &c,
                shading: shading,
                style: StrokeStyle(lineWidth: 0.85, lineJoin: .round),
                opacity: 0.85
            )

            // Grade-distinctive graphite core tip (slender needle for 2H, balanced for 2B, bold broad core for 6B)
            let (leadHalfW, leadStartY, tipY, leadOpacity): (CGFloat, CGFloat, CGFloat, Double) = switch grade {
            case .hard2H: (0.78, -7.2, -10.3, 0.78)
            case .medium2B: (1.15, -6.5, -10.0, 0.94)
            case .soft6B: (1.65, -5.6, -9.5, 1.0)
            }
            var lead = Path()
            lead.move(to: CGPoint(x: -leadHalfW, y: leadStartY))
            lead.addLine(to: CGPoint(x: leadHalfW, y: leadStartY))
            if grade == .soft6B {
                // Slightly broader soft charcoal-like bevel tip for 6B
                lead.addLine(to: CGPoint(x: 0.45, y: tipY))
                lead.addLine(to: CGPoint(x: -0.45, y: tipY))
            } else {
                lead.addLine(to: CGPoint(x: 0, y: tipY))
            }
            lead.closeSubpath()
            fillSubtle(lead, in: &c, shading: shading, opacity: leadOpacity)
        }
    }

    // MARK: - 17. Willow Charcoal (Raw Diagonal Charcoal Stick + Dusty Tip)

    private func drawWillowCharcoal(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        withBrushAxis(in: &ctx, center: CGPoint(x: 11.4, y: 12.6), degrees: 40) { c in
            // Raw organic hand-snapped willow charcoal stick
            var stick = Path()
            stick.move(to: CGPoint(x: -2.4, y: -8.6))
            stick.addLine(to: CGPoint(x: 1.9, y: -9.8))
            stick.addLine(to: CGPoint(x: 2.75, y: -7.8))
            stick.addCurve(
                to: CGPoint(x: 2.55, y: 9.2),
                control1: CGPoint(x: 2.85, y: -2.0),
                control2: CGPoint(x: 2.35, y: 3.5)
            )
            stick.addLine(to: CGPoint(x: -1.8, y: 10.2))
            stick.addLine(to: CGPoint(x: -2.7, y: 8.6))
            stick.addCurve(
                to: CGPoint(x: -2.4, y: -8.6),
                control1: CGPoint(x: -2.6, y: 2.5),
                control2: CGPoint(x: -2.8, y: -3.2)
            )
            stick.closeSubpath()
            c.fill(stick, with: shading)

            // Subtle fibrous charcoal texture grain streaks
            var grain1 = Path()
            grain1.move(to: CGPoint(x: -0.7, y: -5.8))
            grain1.addLine(to: CGPoint(x: -0.85, y: 4.5))
            punchOutStroke(grain1, in: &c, style: StrokeStyle(lineWidth: 0.65, lineCap: .round))

            var grain2 = Path()
            grain2.move(to: CGPoint(x: 0.95, y: -1.5))
            grain2.addLine(to: CGPoint(x: 0.85, y: 6.8))
            punchOutStroke(grain2, in: &c, style: StrokeStyle(lineWidth: 0.55, lineCap: .round))

            // Dusty charcoal crumbs & soft powder edge at the working tip
            let dustSpecs: [(CGFloat, CGFloat, CGFloat, Double)] = [
                (-1.2, -10.8, 0.95, 0.72),
                (1.1, -11.6, 0.80, 0.64),
                (3.6, -9.8, 0.85, 0.66),
                (-3.4, -9.8, 0.72, 0.58),
                (2.9, -11.5, 0.60, 0.52),
            ]
            for (dx, dy, r, op) in dustSpecs {
                fillSubtle(
                    Path(ellipseIn: CGRect(x: dx - r, y: dy - r, width: r * 2, height: r * 2)),
                    in: &c,
                    shading: shading,
                    opacity: op
                )
            }
        }
    }

    // MARK: - 18. Kneaded Eraser (Sculptural Pinched Putty Form)

    // MARK: - Masking Fluid (liquid latex bottle with fine applicator nib)

    private func drawMaskingFluid(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        // Squat latex bottle
        let body = Path(roundedRect: CGRect(x: 5.6, y: 11.0, width: 12.8, height: 10.4), cornerRadius: 2.6)
        ctx.fill(body, with: shading)
        // Shoulder + neck
        var neck = Path()
        neck.move(to: CGPoint(x: 8.2, y: 11.4))
        neck.addLine(to: CGPoint(x: 10.2, y: 7.6))
        neck.addLine(to: CGPoint(x: 13.8, y: 7.6))
        neck.addLine(to: CGPoint(x: 15.8, y: 11.4))
        neck.closeSubpath()
        ctx.fill(neck, with: shading)
        // Fine applicator nib
        var nib = Path()
        nib.move(to: CGPoint(x: 10.8, y: 7.8))
        nib.addLine(to: CGPoint(x: 12.0, y: 2.4))
        nib.addLine(to: CGPoint(x: 13.2, y: 7.8))
        nib.closeSubpath()
        ctx.fill(nib, with: shading)
        // Reserved-white droplet punched through the label
        var drop = Path()
        drop.move(to: CGPoint(x: 12.0, y: 13.0))
        drop.addCurve(
            to: CGPoint(x: 12.0, y: 19.4),
            control1: CGPoint(x: 10.0, y: 15.6),
            control2: CGPoint(x: 9.4, y: 19.4)
        )
        drop.addCurve(
            to: CGPoint(x: 12.0, y: 13.0),
            control1: CGPoint(x: 14.6, y: 19.4),
            control2: CGPoint(x: 14.0, y: 15.6)
        )
        drop.closeSubpath()
        punchOut(drop, in: &ctx)
    }

    // MARK: - Mask Remover (rubber-cement crepe pickup lifting a latex film)

    private func drawMaskRemover(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        // Crepe rubber block, slightly tilted
        var block = ctx
        block.translateBy(x: 12, y: 13)
        block.rotate(by: .degrees(-14))
        let rect = CGRect(x: -7.6, y: -4.4, width: 15.2, height: 8.8)
        block.fill(Path(roundedRect: rect, cornerRadius: 2.2), with: shading)
        // Crepe texture ridges
        for i in 0..<4 {
            var ridge = Path()
            let x = -4.8 + CGFloat(i) * 3.2
            ridge.move(to: CGPoint(x: x, y: -2.6))
            ridge.addLine(to: CGPoint(x: x + 0.8, y: 2.6))
            var eraser = block
            eraser.blendMode = .destinationOut
            eraser.stroke(ridge, with: .color(.black), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
        }
        // Peeled latex curl lifting off the paper
        var curl = Path()
        curl.move(to: CGPoint(x: 3.2, y: 20.8))
        curl.addCurve(
            to: CGPoint(x: 9.6, y: 19.0),
            control1: CGPoint(x: 5.2, y: 20.4),
            control2: CGPoint(x: 7.6, y: 21.2)
        )
        curl.addCurve(
            to: CGPoint(x: 8.2, y: 16.8),
            control1: CGPoint(x: 10.8, y: 17.8),
            control2: CGPoint(x: 9.6, y: 16.4)
        )
        ctx.stroke(curl, with: shading, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        var trail = Path()
        trail.move(to: CGPoint(x: 12.6, y: 21.0))
        trail.addLine(to: CGPoint(x: 20.4, y: 21.0))
        ctx.stroke(trail, with: shading, style: StrokeStyle(lineWidth: 1.1, lineCap: .round, dash: [1.6, 1.6]))
    }

    private func drawKneadedEraser(in ctx: inout GraphicsContext, shading: GraphicsContext.Shading) {
        // Organic pinched sculptural artist's kneaded putty silhouette
        var putty = Path()
        putty.move(to: CGPoint(x: 3.4, y: 12.2))
        // Pinched chisel-nose upper-left edge (used for lifting crisp graphite highlights)
        putty.addCurve(
            to: CGPoint(x: 11.4, y: 5.4),
            control1: CGPoint(x: 4.4, y: 8.2),
            control2: CGPoint(x: 7.4, y: 5.4)
        )
        // Soft sculpted crest rolling into plump thumb-held pillow
        putty.addCurve(
            to: CGPoint(x: 20.6, y: 10.6),
            control1: CGPoint(x: 15.8, y: 5.4),
            control2: CGPoint(x: 20.2, y: 7.0)
        )
        putty.addCurve(
            to: CGPoint(x: 16.8, y: 19.0),
            control1: CGPoint(x: 21.2, y: 14.4),
            control2: CGPoint(x: 19.8, y: 18.0)
        )
        putty.addCurve(
            to: CGPoint(x: 6.4, y: 18.0),
            control1: CGPoint(x: 13.4, y: 20.0),
            control2: CGPoint(x: 9.2, y: 19.6)
        )
        putty.addCurve(
            to: CGPoint(x: 3.4, y: 12.2),
            control1: CGPoint(x: 3.8, y: 16.6),
            control2: CGPoint(x: 2.8, y: 14.4)
        )
        putty.closeSubpath()
        ctx.fill(putty, with: shading)

        // Tactile pinched thumb-dimple crease & highlight fold
        var crease = Path()
        crease.move(to: CGPoint(x: 9.2, y: 13.6))
        crease.addCurve(
            to: CGPoint(x: 16.8, y: 12.6),
            control1: CGPoint(x: 11.4, y: 15.6),
            control2: CGPoint(x: 14.8, y: 15.0)
        )
        punchOutStroke(crease, in: &ctx, style: StrokeStyle(lineWidth: 1.25, lineCap: .round))

        var pinchHighlight = Path()
        pinchHighlight.move(to: CGPoint(x: 6.6, y: 11.6))
        pinchHighlight.addQuadCurve(to: CGPoint(x: 12.6, y: 8.6), control: CGPoint(x: 8.8, y: 9.2))
        punchOutStroke(pinchHighlight, in: &ctx, style: StrokeStyle(lineWidth: 0.85, lineCap: .round))
    }
}
