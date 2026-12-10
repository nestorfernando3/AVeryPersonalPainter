import SwiftUI

// MARK: - AQUA • Atelier Bespoke Refractive Glass Iconography

/// Bespoke AQUA • Atelier glass iconography for the floating left tool dock and bottom organic liquid ribbon.
enum AquaDockIconKind: Sendable {
    case waterDrop, splatterDrops, eyedropper, mistSpray, paletteKnife, dynamicsSliders, clearBin
    case waterTumbler, washCurve, dryHatch, expressiveBrush
}

/// Optical color palette resolved per `(colorScheme, isActive)` for crisp Light Stone and Dark Neutral legibility.
private struct AquaIconPalette: Sendable {
    let stroke: Color
    let secondaryStroke: Color
    let glassTop: Color
    let glassMid: Color
    let glassBottom: Color
    let waterLight: Color
    let waterDeep: Color
    let highlight: Color
    let activeGlow: Color

    init(scheme: ColorScheme, isActive: Bool) {
        if scheme == .dark {
            if isActive {
                self.stroke = Color(.displayP3, red: 0.62, green: 0.88, blue: 1.0, opacity: 1.0)
                self.secondaryStroke = Color(.displayP3, red: 0.44, green: 0.78, blue: 0.98, opacity: 0.78)
                self.glassTop = Color.white.opacity(0.46)
                self.glassMid = Color(.displayP3, red: 0.46, green: 0.82, blue: 1.0, opacity: 0.34)
                self.glassBottom = Color(.displayP3, red: 0.18, green: 0.58, blue: 0.94, opacity: 0.42)
                self.waterLight = Color(.displayP3, red: 0.60, green: 0.90, blue: 1.0, opacity: 0.92)
                self.waterDeep = Color(.displayP3, red: 0.18, green: 0.62, blue: 0.96, opacity: 0.96)
                self.highlight = Color.white.opacity(0.95)
                self.activeGlow = Color(.displayP3, red: 0.38, green: 0.80, blue: 1.0, opacity: 0.48)
            } else {
                self.stroke = Color(.displayP3, red: 0.78, green: 0.87, blue: 0.95, opacity: 0.88)
                self.secondaryStroke = Color(.displayP3, red: 0.64, green: 0.76, blue: 0.88, opacity: 0.60)
                self.glassTop = Color.white.opacity(0.28)
                self.glassMid = Color(.displayP3, red: 0.56, green: 0.82, blue: 0.98, opacity: 0.16)
                self.glassBottom = Color(.displayP3, red: 0.24, green: 0.58, blue: 0.88, opacity: 0.22)
                self.waterLight = Color(.displayP3, red: 0.54, green: 0.85, blue: 0.99, opacity: 0.78)
                self.waterDeep = Color(.displayP3, red: 0.20, green: 0.59, blue: 0.90, opacity: 0.86)
                self.highlight = Color.white.opacity(0.88)
                self.activeGlow = .clear
            }
        } else {
            if isActive {
                self.stroke = Color(.displayP3, red: 0.06, green: 0.39, blue: 0.76, opacity: 0.98)
                self.secondaryStroke = Color(.displayP3, red: 0.14, green: 0.50, blue: 0.84, opacity: 0.74)
                self.glassTop = Color.white.opacity(0.90)
                self.glassMid = Color(.displayP3, red: 0.64, green: 0.89, blue: 1.0, opacity: 0.62)
                self.glassBottom = Color(.displayP3, red: 0.22, green: 0.64, blue: 0.94, opacity: 0.52)
                self.waterLight = Color(.displayP3, red: 0.54, green: 0.87, blue: 1.0, opacity: 0.92)
                self.waterDeep = Color(.displayP3, red: 0.11, green: 0.51, blue: 0.88, opacity: 0.96)
                self.highlight = Color.white.opacity(0.98)
                self.activeGlow = Color(.displayP3, red: 0.16, green: 0.58, blue: 0.92, opacity: 0.34)
            } else {
                self.stroke = Color(.displayP3, red: 0.24, green: 0.37, blue: 0.50, opacity: 0.88)
                self.secondaryStroke = Color(.displayP3, red: 0.34, green: 0.48, blue: 0.62, opacity: 0.62)
                self.glassTop = Color.white.opacity(0.82)
                self.glassMid = Color(.displayP3, red: 0.72, green: 0.89, blue: 0.98, opacity: 0.42)
                self.glassBottom = Color(.displayP3, red: 0.35, green: 0.66, blue: 0.88, opacity: 0.30)
                self.waterLight = Color(.displayP3, red: 0.58, green: 0.87, blue: 0.99, opacity: 0.80)
                self.waterDeep = Color(.displayP3, red: 0.22, green: 0.60, blue: 0.89, opacity: 0.88)
                self.highlight = Color.white.opacity(0.96)
                self.activeGlow = .clear
            }
        }
    }
}

/// High-precision bespoke SwiftUI `Canvas` glass vector icon with fine steel-blue/ice-glass strokes,
/// translucent cerulean internal water sheen, and crisp specular catchlights.
struct AquaDockIcon: View {
    let kind: AquaDockIconKind
    let size: CGFloat
    let isActive: Bool

    @Environment(\.colorScheme) private var colorScheme

    init(_ kind: AquaDockIconKind, size: CGFloat = 20, isActive: Bool = false) {
        self.kind = kind
        self.size = size
        self.isActive = isActive
    }

    var body: some View {
        let palette = AquaIconPalette(scheme: colorScheme, isActive: isActive)
        let active = isActive
        let iconKind = kind

        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            guard s > 1 else { return }
            let originX = (canvasSize.width - s) * 0.5
            let originY = (canvasSize.height - s) * 0.5
            let u = s / 20.0

            context.drawLayer { layer in
                layer.translateBy(x: originX, y: originY)
                switch iconKind {
                case .waterDrop:
                    Self.drawWaterDrop(in: &layer, s: s, u: u, palette: palette, isActive: active)
                case .splatterDrops:
                    Self.drawSplatterDrops(in: &layer, s: s, u: u, palette: palette, isActive: active)
                case .eyedropper:
                    Self.drawEyedropper(in: &layer, s: s, u: u, palette: palette, isActive: active)
                case .mistSpray:
                    Self.drawMistSpray(in: &layer, s: s, u: u, palette: palette, isActive: active)
                case .paletteKnife:
                    Self.drawPaletteKnife(in: &layer, s: s, u: u, palette: palette, isActive: active)
                case .dynamicsSliders:
                    Self.drawDynamicsSliders(in: &layer, s: s, u: u, palette: palette, isActive: active)
                case .clearBin:
                    Self.drawClearBin(in: &layer, s: s, u: u, palette: palette, isActive: active)
                case .waterTumbler:
                    Self.drawWaterTumbler(in: &layer, s: s, u: u, palette: palette, isActive: active)
                case .washCurve:
                    Self.drawWashCurve(in: &layer, s: s, u: u, palette: palette, isActive: active)
                case .dryHatch:
                    Self.drawDryHatch(in: &layer, s: s, u: u, palette: palette, isActive: active)
                case .expressiveBrush:
                    Self.drawExpressiveBrush(in: &layer, s: s, u: u, palette: palette, isActive: active)
                }
            }
        }
        .frame(width: size, height: size)
        .shadow(
            color: isActive ? palette.activeGlow : .clear,
            radius: isActive ? 4.5 : 0,
            y: isActive ? 1 : 0
        )
        .allowsHitTesting(false)
    }

    // MARK: - Shared Droplet Primitive

    private nonisolated static func dropletPath(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let midX = rect.midX
        let waistY = rect.minY + h * 0.63

        var path = Path()
        path.move(to: CGPoint(x: midX, y: rect.minY))
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: waistY),
            control1: CGPoint(x: midX + w * 0.08, y: rect.minY + h * 0.15),
            control2: CGPoint(x: rect.maxX, y: rect.minY + h * 0.39)
        )
        path.addCurve(
            to: CGPoint(x: midX, y: rect.maxY),
            control1: CGPoint(x: rect.maxX, y: rect.minY + h * 0.84),
            control2: CGPoint(x: midX + w * 0.28, y: rect.maxY)
        )
        path.addCurve(
            to: CGPoint(x: rect.minX, y: waistY),
            control1: CGPoint(x: midX - w * 0.28, y: rect.maxY),
            control2: CGPoint(x: rect.minX, y: rect.minY + h * 0.84)
        )
        path.addCurve(
            to: CGPoint(x: midX, y: rect.minY),
            control1: CGPoint(x: rect.minX, y: rect.minY + h * 0.39),
            control2: CGPoint(x: midX - w * 0.08, y: rect.minY + h * 0.15)
        )
        path.closeSubpath()
        return path
    }

    private nonisolated static func renderCrystalDroplet(
        in context: inout GraphicsContext,
        rect: CGRect,
        strokeWidth: CGFloat,
        palette: AquaIconPalette
    ) {
        let path = dropletPath(in: rect)

        // Translucent refractive glass body
        context.fill(
            path,
            with: .linearGradient(
                Gradient(colors: [palette.glassTop, palette.glassMid, palette.waterLight.opacity(0.62)]),
                startPoint: CGPoint(x: rect.minX, y: rect.minY),
                endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
            )
        )

        // Lower belly cerulean caustic pool
        context.fill(
            path,
            with: .radialGradient(
                Gradient(colors: [palette.waterDeep.opacity(0.58), palette.waterLight.opacity(0.18), .clear]),
                center: CGPoint(x: rect.midX + rect.width * 0.04, y: rect.minY + rect.height * 0.74),
                startRadius: 0.5,
                endRadius: rect.width * 0.55
            )
        )

        // Curved white specular catchlight arc along upper-left shoulder
        var gleam = Path()
        gleam.move(to: CGPoint(x: rect.minX + rect.width * 0.34, y: rect.minY + rect.height * 0.37))
        gleam.addQuadCurve(
            to: CGPoint(x: rect.minX + rect.width * 0.26, y: rect.minY + rect.height * 0.62),
            control: CGPoint(x: rect.minX + rect.width * 0.24, y: rect.minY + rect.height * 0.50)
        )
        context.stroke(
            gleam,
            with: .color(palette.highlight),
            style: StrokeStyle(lineWidth: max(strokeWidth * 1.1, 1.0), lineCap: .round)
        )

        // Secondary micro sparkle dot below the gleam
        let dotR = max(rect.width * 0.075, 0.7)
        let dotRect = CGRect(
            x: rect.minX + rect.width * 0.31 - dotR,
            y: rect.minY + rect.height * 0.73 - dotR,
            width: dotR * 2,
            height: dotR * 2
        )
        context.fill(Path(ellipseIn: dotRect), with: .color(palette.highlight.opacity(0.88)))

        // Crisp steel-blue / ice-glass contour
        context.stroke(
            path,
            with: .color(palette.stroke),
            style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round)
        )
    }

    // MARK: - 1. Water Drop

    private nonisolated static func drawWaterDrop(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let dropRect = CGRect(x: s * 0.20, y: s * 0.08, width: s * 0.60, height: s * 0.84)
        renderCrystalDroplet(in: &context, rect: dropRect, strokeWidth: (isActive ? 1.25 : 1.1) * u, palette: palette)
    }

    // MARK: - 2. Splatter Drops (3 organic liquid droplets)

    private nonisolated static func drawSplatterDrops(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.15 : 1.0) * u

        // Primary lower-left water droplet
        let mainRect = CGRect(x: s * 0.14, y: s * 0.34, width: s * 0.44, height: s * 0.58)
        renderCrystalDroplet(in: &context, rect: mainRect, strokeWidth: lw, palette: palette)

        // Secondary upper-right sleek droplet
        let topRect = CGRect(x: s * 0.56, y: s * 0.09, width: s * 0.30, height: s * 0.40)
        renderCrystalDroplet(in: &context, rect: topRect, strokeWidth: lw * 0.92, palette: palette)

        // Third crystalline micro-bead on lower-right
        let beadRect = CGRect(x: s * 0.64, y: s * 0.58, width: s * 0.22, height: s * 0.22)
        let beadPath = Path(ellipseIn: beadRect)
        context.fill(
            beadPath,
            with: .radialGradient(
                Gradient(colors: [palette.highlight.opacity(0.90), palette.waterLight, palette.waterDeep.opacity(0.75)]),
                center: CGPoint(x: beadRect.minX + beadRect.width * 0.34, y: beadRect.minY + beadRect.height * 0.32),
                startRadius: 0.3,
                endRadius: beadRect.width * 0.68
            )
        )
        context.stroke(beadPath, with: .color(palette.stroke), lineWidth: lw * 0.88)
    }

    // MARK: - 3. Eyedropper (45° crystal glass pipette)

    private nonisolated static func drawEyedropper(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.15 : 1.02) * u

        context.drawLayer { layer in
            layer.translateBy(x: s * 0.50, y: s * 0.50)
            layer.rotate(by: .degrees(45))

            // Squeezable crystal bulb (top)
            let bulbRect = CGRect(x: -s * 0.115, y: -s * 0.46, width: s * 0.23, height: s * 0.29)
            let bulbPath = Path(roundedRect: bulbRect, cornerRadius: s * 0.115)
            layer.fill(
                bulbPath,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop, palette.glassMid, palette.glassBottom]),
                    startPoint: CGPoint(x: bulbRect.minX, y: bulbRect.midY),
                    endPoint: CGPoint(x: bulbRect.maxX, y: bulbRect.midY)
                )
            )
            layer.stroke(bulbPath, with: .color(palette.stroke), lineWidth: lw)

            // Glass flange collar separating bulb & barrel
            let collarRect = CGRect(x: -s * 0.165, y: -s * 0.19, width: s * 0.33, height: s * 0.075)
            let collarPath = Path(roundedRect: collarRect, cornerRadius: s * 0.038)
            layer.fill(
                collarPath,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop, palette.glassMid]),
                    startPoint: CGPoint(x: collarRect.minX, y: collarRect.midY),
                    endPoint: CGPoint(x: collarRect.maxX, y: collarRect.midY)
                )
            )
            layer.stroke(collarPath, with: .color(palette.stroke), lineWidth: lw * 0.95)

            // Tapered glass tube body
            var tube = Path()
            tube.move(to: CGPoint(x: -s * 0.08, y: -s * 0.115))
            tube.addLine(to: CGPoint(x: s * 0.08, y: -s * 0.115))
            tube.addLine(to: CGPoint(x: s * 0.07, y: s * 0.22))
            tube.addLine(to: CGPoint(x: s * 0.025, y: s * 0.37))
            tube.addQuadCurve(
                to: CGPoint(x: -s * 0.025, y: s * 0.37),
                control: CGPoint(x: 0, y: s * 0.40)
            )
            tube.addLine(to: CGPoint(x: -s * 0.07, y: s * 0.22))
            tube.closeSubpath()

            layer.fill(
                tube,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop.opacity(0.85), palette.glassMid]),
                    startPoint: CGPoint(x: -s * 0.08, y: 0),
                    endPoint: CGPoint(x: s * 0.08, y: 0)
                )
            )

            // Luminous cerulean pigment liquid inside the lower half of the tube
            layer.drawLayer { liquidLayer in
                liquidLayer.clip(to: tube)
                let liquidRect = CGRect(x: -s * 0.10, y: s * 0.06, width: s * 0.20, height: s * 0.35)
                liquidLayer.fill(
                    Path(liquidRect),
                    with: .linearGradient(
                        Gradient(colors: [palette.waterLight, palette.waterDeep]),
                        startPoint: CGPoint(x: 0, y: s * 0.06),
                        endPoint: CGPoint(x: 0, y: s * 0.39)
                    )
                )
            }

            // Crisp specular glass streak down the left wall of bulb & tube
            var glare = Path()
            glare.move(to: CGPoint(x: -s * 0.048, y: -s * 0.39))
            glare.addLine(to: CGPoint(x: -s * 0.048, y: -s * 0.24))
            glare.move(to: CGPoint(x: -s * 0.036, y: -s * 0.06))
            glare.addLine(to: CGPoint(x: -s * 0.032, y: s * 0.20))
            layer.stroke(
                glare,
                with: .color(palette.highlight.opacity(0.92)),
                style: StrokeStyle(lineWidth: max(0.85 * u, 0.75), lineCap: .round)
            )

            layer.stroke(
                tube,
                with: .color(palette.stroke),
                style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
            )
        }

        // Tiny crystalline micro-droplet suspended just off the lower-left tip
        let tipDrop = CGRect(x: s * 0.08, y: s * 0.80, width: s * 0.11, height: s * 0.14)
        let tipPath = dropletPath(in: tipDrop)
        context.fill(tipPath, with: .color(palette.waterLight))
        context.stroke(tipPath, with: .color(palette.stroke), lineWidth: 0.75 * u)
    }

    // MARK: - 4. Mist Spray Atomizer Bottle

    private nonisolated static func drawMistSpray(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.15 : 1.02) * u

        // Crystal atomizer bottle body with sculpted glass shoulder
        var bodyPath = Path()
        bodyPath.move(to: CGPoint(x: s * 0.32, y: s * 0.31))
        bodyPath.addLine(to: CGPoint(x: s * 0.48, y: s * 0.31))
        bodyPath.addQuadCurve(to: CGPoint(x: s * 0.62, y: s * 0.43), control: CGPoint(x: s * 0.62, y: s * 0.33))
        bodyPath.addLine(to: CGPoint(x: s * 0.62, y: s * 0.84))
        bodyPath.addQuadCurve(to: CGPoint(x: s * 0.55, y: s * 0.91), control: CGPoint(x: s * 0.62, y: s * 0.91))
        bodyPath.addLine(to: CGPoint(x: s * 0.25, y: s * 0.91))
        bodyPath.addQuadCurve(to: CGPoint(x: s * 0.18, y: s * 0.84), control: CGPoint(x: s * 0.18, y: s * 0.91))
        bodyPath.addLine(to: CGPoint(x: s * 0.18, y: s * 0.43))
        bodyPath.addQuadCurve(to: CGPoint(x: s * 0.32, y: s * 0.31), control: CGPoint(x: s * 0.18, y: s * 0.33))
        bodyPath.closeSubpath()

        context.fill(
            bodyPath,
            with: .linearGradient(
                Gradient(colors: [palette.glassTop, palette.glassMid, palette.glassBottom]),
                startPoint: CGPoint(x: s * 0.18, y: s * 0.31),
                endPoint: CGPoint(x: s * 0.62, y: s * 0.91)
            )
        )

        // Luminous rippling water inside the lower ~58% of the glass bottle
        context.drawLayer { waterLayer in
            waterLayer.clip(to: bodyPath)
            var water = Path()
            water.move(to: CGPoint(x: s * 0.16, y: s * 0.58))
            water.addCurve(
                to: CGPoint(x: s * 0.64, y: s * 0.57),
                control1: CGPoint(x: s * 0.32, y: s * 0.63),
                control2: CGPoint(x: s * 0.48, y: s * 0.53)
            )
            water.addLine(to: CGPoint(x: s * 0.64, y: s * 0.93))
            water.addLine(to: CGPoint(x: s * 0.16, y: s * 0.93))
            water.closeSubpath()

            waterLayer.fill(
                water,
                with: .linearGradient(
                    Gradient(colors: [palette.waterLight.opacity(0.86), palette.waterDeep.opacity(0.90)]),
                    startPoint: CGPoint(x: s * 0.40, y: s * 0.56),
                    endPoint: CGPoint(x: s * 0.40, y: s * 0.91)
                )
            )
        }

        // Delicate translucent internal dip straw
        var straw = Path()
        straw.move(to: CGPoint(x: s * 0.40, y: s * 0.32))
        straw.addLine(to: CGPoint(x: s * 0.34, y: s * 0.85))
        context.stroke(
            straw,
            with: .color(palette.secondaryStroke.opacity(0.65)),
            style: StrokeStyle(lineWidth: 0.78 * u, lineCap: .round)
        )

        // Left wall vertical glass highlight strip
        var wallGlare = Path()
        wallGlare.move(to: CGPoint(x: s * 0.245, y: s * 0.46))
        wallGlare.addLine(to: CGPoint(x: s * 0.245, y: s * 0.82))
        context.stroke(
            wallGlare,
            with: .color(palette.highlight.opacity(0.92)),
            style: StrokeStyle(lineWidth: 1.0 * u, lineCap: .round)
        )

        context.stroke(
            bodyPath,
            with: .color(palette.stroke),
            style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
        )

        // Neck & spray nozzle actuator head
        let neckRect = CGRect(x: s * 0.33, y: s * 0.23, width: s * 0.14, height: s * 0.085)
        let neckPath = Path(roundedRect: neckRect, cornerRadius: s * 0.02)
        context.fill(neckPath, with: .color(palette.glassTop))
        context.stroke(neckPath, with: .color(palette.stroke), lineWidth: lw * 0.9)

        let headRect = CGRect(x: s * 0.30, y: s * 0.11, width: s * 0.24, height: s * 0.125)
        let headPath = Path(roundedRect: headRect, cornerRadius: s * 0.04)
        context.fill(
            headPath,
            with: .linearGradient(
                Gradient(colors: [palette.glassTop, palette.glassMid]),
                startPoint: CGPoint(x: headRect.minX, y: headRect.minY),
                endPoint: CGPoint(x: headRect.maxX, y: headRect.maxY)
            )
        )
        context.stroke(headPath, with: .color(palette.stroke), lineWidth: lw * 0.95)

        // Fanned fine mist micro-droplets spraying out to the right
        let mistDots: [(CGFloat, CGFloat, CGFloat, Double)] = [
            (0.64, 0.17, 0.036, 0.90),
            (0.74, 0.11, 0.032, 0.84),
            (0.75, 0.22, 0.030, 0.80),
            (0.85, 0.08, 0.026, 0.68),
            (0.86, 0.18, 0.028, 0.74),
            (0.84, 0.29, 0.024, 0.62),
        ]
        for (mx, my, mr, alpha) in mistDots {
            let r = s * mr
            let rect = CGRect(x: s * mx - r, y: s * my - r, width: r * 2, height: r * 2)
            let p = Path(ellipseIn: rect)
            context.fill(p, with: .color(palette.waterDeep.opacity(alpha)))
            context.stroke(p, with: .color(palette.stroke.opacity(alpha * 0.7)), lineWidth: 0.45 * u)
        }
    }

    // MARK: - 5. Palette Knife (Sculpted faceted crystal artist knife)

    private nonisolated static func drawPaletteKnife(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.15 : 1.02) * u

        context.drawLayer { layer in
            layer.translateBy(x: s * 0.50, y: s * 0.50)
            layer.rotate(by: .degrees(44))

            // Elongated sculpted trowel blade (top)
            var blade = Path()
            blade.move(to: CGPoint(x: 0, y: -s * 0.48))
            blade.addCurve(
                to: CGPoint(x: s * 0.135, y: -s * 0.09),
                control1: CGPoint(x: s * 0.09, y: -s * 0.36),
                control2: CGPoint(x: s * 0.145, y: -s * 0.20)
            )
            blade.addQuadCurve(
                to: CGPoint(x: s * 0.036, y: s * 0.05),
                control: CGPoint(x: s * 0.11, y: s * 0.01)
            )
            blade.addLine(to: CGPoint(x: -s * 0.036, y: s * 0.05))
            blade.addQuadCurve(
                to: CGPoint(x: -s * 0.135, y: -s * 0.09),
                control: CGPoint(x: -s * 0.11, y: s * 0.01)
            )
            blade.addCurve(
                to: CGPoint(x: 0, y: -s * 0.48),
                control1: CGPoint(x: -s * 0.145, y: -s * 0.20),
                control2: CGPoint(x: -s * 0.09, y: -s * 0.36)
            )
            blade.closeSubpath()

            // Two-tone crystal facet shading across left & right halves of the blade
            layer.fill(
                blade,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop, palette.glassMid, palette.waterLight.opacity(0.45)]),
                    startPoint: CGPoint(x: -s * 0.14, y: -s * 0.25),
                    endPoint: CGPoint(x: s * 0.14, y: -s * 0.05)
                )
            )

            // Crisp specular facet ridge running down the center of the blade
            var ridge = Path()
            ridge.move(to: CGPoint(x: -s * 0.012, y: -s * 0.41))
            ridge.addLine(to: CGPoint(x: -s * 0.012, y: -s * 0.01))
            layer.stroke(
                ridge,
                with: .color(palette.highlight.opacity(0.92)),
                style: StrokeStyle(lineWidth: 0.9 * u, lineCap: .round)
            )

            layer.stroke(
                blade,
                with: .color(palette.stroke),
                style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
            )

            // Slim neck / ferrule stem
            let neckRect = CGRect(x: -s * 0.032, y: s * 0.05, width: s * 0.064, height: s * 0.105)
            layer.fill(Path(neckRect), with: .color(palette.glassMid))
            layer.stroke(Path(neckRect), with: .color(palette.stroke), lineWidth: lw * 0.92)

            // Ergonomic tapered crystal handle (bottom)
            var handle = Path()
            handle.move(to: CGPoint(x: -s * 0.052, y: s * 0.155))
            handle.addLine(to: CGPoint(x: s * 0.052, y: s * 0.155))
            handle.addCurve(
                to: CGPoint(x: s * 0.072, y: s * 0.40),
                control1: CGPoint(x: s * 0.076, y: s * 0.24),
                control2: CGPoint(x: s * 0.082, y: s * 0.34)
            )
            handle.addArc(
                center: CGPoint(x: 0, y: s * 0.40),
                radius: s * 0.072,
                startAngle: .degrees(0),
                endAngle: .degrees(180),
                clockwise: false
            )
            handle.addCurve(
                to: CGPoint(x: -s * 0.052, y: s * 0.155),
                control1: CGPoint(x: -s * 0.082, y: s * 0.34),
                control2: CGPoint(x: -s * 0.076, y: s * 0.24)
            )
            handle.closeSubpath()

            layer.fill(
                handle,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop, palette.glassBottom]),
                    startPoint: CGPoint(x: -s * 0.08, y: s * 0.20),
                    endPoint: CGPoint(x: s * 0.08, y: s * 0.44)
                )
            )
            layer.stroke(handle, with: .color(palette.stroke), lineWidth: lw)

            // Specular highlight along left side of handle
            var handleGlare = Path()
            handleGlare.move(to: CGPoint(x: -s * 0.025, y: s * 0.20))
            handleGlare.addLine(to: CGPoint(x: -s * 0.030, y: s * 0.38))
            layer.stroke(
                handleGlare,
                with: .color(palette.highlight.opacity(0.85)),
                style: StrokeStyle(lineWidth: 0.75 * u, lineCap: .round)
            )
        }
    }

    // MARK: - 6. Dynamics Sliders (3 horizontal glass tracks with crystal beads)

    private nonisolated static func drawDynamicsSliders(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.15 : 1.0) * u
        let rows: [(CGFloat, CGFloat)] = [
            (0.24, 0.65),
            (0.50, 0.35),
            (0.76, 0.68),
        ]
        let leftX = s * 0.13
        let rightX = s * 0.87
        let knobR = s * 0.095

        for (ry, kxFrac) in rows {
            let y = s * ry
            let kx = s * kxFrac

            // Full translucent rail track
            var track = Path()
            track.move(to: CGPoint(x: leftX, y: y))
            track.addLine(to: CGPoint(x: rightX, y: y))
            context.stroke(
                track,
                with: .color(palette.secondaryStroke.opacity(0.72)),
                style: StrokeStyle(lineWidth: 1.35 * u, lineCap: .round)
            )

            // Illuminated cerulean active portion to left of knob
            var activeRail = Path()
            activeRail.move(to: CGPoint(x: leftX, y: y))
            activeRail.addLine(to: CGPoint(x: kx, y: y))
            context.stroke(
                activeRail,
                with: .linearGradient(
                    Gradient(colors: [palette.waterLight, palette.waterDeep]),
                    startPoint: CGPoint(x: leftX, y: y),
                    endPoint: CGPoint(x: kx, y: y)
                ),
                style: StrokeStyle(lineWidth: 1.55 * u, lineCap: .round)
            )

            // Floating crystal glass knob bead
            let knobRect = CGRect(x: kx - knobR, y: y - knobR, width: knobR * 2, height: knobR * 2)
            let knobPath = Path(ellipseIn: knobRect)
            context.fill(
                knobPath,
                with: .radialGradient(
                    Gradient(colors: [palette.highlight, palette.glassMid, palette.waterLight.opacity(0.65)]),
                    center: CGPoint(x: kx - knobR * 0.28, y: y - knobR * 0.30),
                    startRadius: 0.2,
                    endRadius: knobR * 1.25
                )
            )
            context.stroke(knobPath, with: .color(palette.stroke), lineWidth: lw * 0.92)
        }
    }

    // MARK: - 7. Clear Bin (Sculpted fluted crystal canister)

    private nonisolated static func drawClearBin(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.15 : 1.02) * u

        // Arched lid handle
        var handle = Path()
        handle.move(to: CGPoint(x: s * 0.37, y: s * 0.24))
        handle.addLine(to: CGPoint(x: s * 0.37, y: s * 0.18))
        handle.addQuadCurve(to: CGPoint(x: s * 0.43, y: s * 0.13), control: CGPoint(x: s * 0.37, y: s * 0.13))
        handle.addLine(to: CGPoint(x: s * 0.57, y: s * 0.13))
        handle.addQuadCurve(to: CGPoint(x: s * 0.63, y: s * 0.18), control: CGPoint(x: s * 0.63, y: s * 0.13))
        handle.addLine(to: CGPoint(x: s * 0.63, y: s * 0.24))
        context.stroke(
            handle,
            with: .color(palette.stroke),
            style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
        )

        // Tapered translucent crystal canister body
        var body = Path()
        body.move(to: CGPoint(x: s * 0.23, y: s * 0.30))
        body.addLine(to: CGPoint(x: s * 0.77, y: s * 0.30))
        body.addLine(to: CGPoint(x: s * 0.72, y: s * 0.83))
        body.addQuadCurve(to: CGPoint(x: s * 0.65, y: s * 0.90), control: CGPoint(x: s * 0.71, y: s * 0.90))
        body.addLine(to: CGPoint(x: s * 0.35, y: s * 0.90))
        body.addQuadCurve(to: CGPoint(x: s * 0.28, y: s * 0.83), control: CGPoint(x: s * 0.29, y: s * 0.90))
        body.closeSubpath()

        context.fill(
            body,
            with: .linearGradient(
                Gradient(colors: [palette.glassTop, palette.glassMid, palette.glassBottom]),
                startPoint: CGPoint(x: s * 0.23, y: s * 0.30),
                endPoint: CGPoint(x: s * 0.77, y: s * 0.90)
            )
        )

        // 3 delicate vertical fluted crystal ribs
        let flutes: [(CGFloat, CGFloat)] = [
            (0.37, 0.39),
            (0.50, 0.50),
            (0.63, 0.61),
        ]
        for (topX, botX) in flutes {
            var rib = Path()
            rib.move(to: CGPoint(x: s * topX, y: s * 0.42))
            rib.addLine(to: CGPoint(x: s * botX, y: s * 0.78))
            context.stroke(
                rib,
                with: .color(palette.secondaryStroke.opacity(0.75)),
                style: StrokeStyle(lineWidth: 0.9 * u, lineCap: .round)
            )

            // Adjacent specular glint edge
            var glint = Path()
            glint.move(to: CGPoint(x: s * topX - 0.8 * u, y: s * 0.43))
            glint.addLine(to: CGPoint(x: s * botX - 0.8 * u, y: s * 0.76))
            context.stroke(
                glint,
                with: .color(palette.highlight.opacity(0.65)),
                style: StrokeStyle(lineWidth: 0.55 * u, lineCap: .round)
            )
        }

        context.stroke(
            body,
            with: .color(palette.stroke),
            style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
        )

        // Crisp beveled crystal lid bar
        let lidRect = CGRect(x: s * 0.16, y: s * 0.23, width: s * 0.68, height: s * 0.075)
        let lidPath = Path(roundedRect: lidRect, cornerRadius: s * 0.038)
        context.fill(
            lidPath,
            with: .linearGradient(
                Gradient(colors: [palette.highlight.opacity(0.92), palette.glassMid]),
                startPoint: CGPoint(x: lidRect.midX, y: lidRect.minY),
                endPoint: CGPoint(x: lidRect.midX, y: lidRect.maxY)
            )
        )
        context.stroke(lidPath, with: .color(palette.stroke), lineWidth: lw)
    }

    // MARK: - 8. Water Tumbler (Crystal glass cup half-filled with rippling cerulean water)

    private nonisolated static func drawWaterTumbler(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.2 : 1.05) * u

        // Tapered crystal studio tumbler silhouette
        var glassBody = Path()
        glassBody.move(to: CGPoint(x: s * 0.16, y: s * 0.20))
        glassBody.addLine(to: CGPoint(x: s * 0.84, y: s * 0.20))
        glassBody.addLine(to: CGPoint(x: s * 0.76, y: s * 0.82))
        glassBody.addQuadCurve(
            to: CGPoint(x: s * 0.66, y: s * 0.90),
            control: CGPoint(x: s * 0.75, y: s * 0.90)
        )
        glassBody.addLine(to: CGPoint(x: s * 0.34, y: s * 0.90))
        glassBody.addQuadCurve(
            to: CGPoint(x: s * 0.24, y: s * 0.82),
            control: CGPoint(x: s * 0.25, y: s * 0.90)
        )
        glassBody.closeSubpath()

        // Translucent clear crystal glass walls
        context.fill(
            glassBody,
            with: .linearGradient(
                Gradient(colors: [palette.glassTop.opacity(0.75), palette.glassMid.opacity(0.50), palette.glassTop.opacity(0.78)]),
                startPoint: CGPoint(x: s * 0.16, y: s * 0.50),
                endPoint: CGPoint(x: s * 0.84, y: s * 0.50)
            )
        )

        // Luminous rippling cerulean water inside the lower half of the glass
        context.drawLayer { waterLayer in
            waterLayer.clip(to: glassBody)

            var waterFill = Path()
            waterFill.move(to: CGPoint(x: s * 0.18, y: s * 0.49))
            waterFill.addCurve(
                to: CGPoint(x: s * 0.82, y: s * 0.48),
                control1: CGPoint(x: s * 0.37, y: s * 0.56),
                control2: CGPoint(x: s * 0.61, y: s * 0.42)
            )
            waterFill.addLine(to: CGPoint(x: s * 0.80, y: s * 0.83))
            waterFill.addLine(to: CGPoint(x: s * 0.20, y: s * 0.83))
            waterFill.closeSubpath()

            waterLayer.fill(
                waterFill,
                with: .linearGradient(
                    Gradient(colors: [palette.waterLight.opacity(0.90), palette.waterDeep.opacity(0.94)]),
                    startPoint: CGPoint(x: s * 0.50, y: s * 0.46),
                    endPoint: CGPoint(x: s * 0.50, y: s * 0.83)
                )
            )

            // Shimmering bright meniscus wave surface highlight
            var waveRim = Path()
            waveRim.move(to: CGPoint(x: s * 0.21, y: s * 0.49))
            waveRim.addCurve(
                to: CGPoint(x: s * 0.79, y: s * 0.48),
                control1: CGPoint(x: s * 0.38, y: s * 0.56),
                control2: CGPoint(x: s * 0.61, y: s * 0.42)
            )
            waterLayer.stroke(
                waveRim,
                with: .color(palette.highlight.opacity(0.95)),
                style: StrokeStyle(lineWidth: 1.15 * u, lineCap: .round)
            )

            // Thick optical crystal base refraction band at bottom of tumbler
            let baseSlab = CGRect(x: s * 0.22, y: s * 0.82, width: s * 0.56, height: s * 0.09)
            waterLayer.fill(
                Path(baseSlab),
                with: .linearGradient(
                    Gradient(colors: [palette.highlight.opacity(0.85), palette.waterLight.opacity(0.45)]),
                    startPoint: CGPoint(x: s * 0.50, y: s * 0.82),
                    endPoint: CGPoint(x: s * 0.50, y: s * 0.90)
                )
            )
        }

        // Crisp curved vertical specular reflection stripe along left glass wall
        var leftGlare = Path()
        leftGlare.move(to: CGPoint(x: s * 0.255, y: s * 0.30))
        leftGlare.addLine(to: CGPoint(x: s * 0.305, y: s * 0.77))
        context.stroke(
            leftGlare,
            with: .color(palette.highlight.opacity(0.92)),
            style: StrokeStyle(lineWidth: 1.25 * u, lineCap: .round)
        )

        // Outer glass contour (sides + base)
        var outerContour = Path()
        outerContour.move(to: CGPoint(x: s * 0.16, y: s * 0.20))
        outerContour.addLine(to: CGPoint(x: s * 0.24, y: s * 0.82))
        outerContour.addQuadCurve(to: CGPoint(x: s * 0.34, y: s * 0.90), control: CGPoint(x: s * 0.25, y: s * 0.90))
        outerContour.addLine(to: CGPoint(x: s * 0.66, y: s * 0.90))
        outerContour.addQuadCurve(to: CGPoint(x: s * 0.76, y: s * 0.82), control: CGPoint(x: s * 0.75, y: s * 0.90))
        outerContour.addLine(to: CGPoint(x: s * 0.84, y: s * 0.20))
        context.stroke(
            outerContour,
            with: .color(palette.stroke),
            style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
        )

        // Elliptical crystal rim at top of tumbler
        let rimRect = CGRect(x: s * 0.16, y: s * 0.135, width: s * 0.68, height: s * 0.13)
        let rimPath = Path(ellipseIn: rimRect)
        context.fill(rimPath, with: .color(palette.glassTop.opacity(0.55)))
        context.stroke(rimPath, with: .color(palette.stroke), lineWidth: lw * 0.95)
    }

    // MARK: - 9. Wash Curve (Expressive calligraphic fluid S-stroke)

    private nonisolated static func drawWashCurve(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        // Variable-width tapered watercolor wash ribbon sweeping left-to-right
        var ribbon = Path()
        ribbon.move(to: CGPoint(x: s * 0.08, y: s * 0.63))
        // Upper edge swelling over the first crest, dipping into the right valley, tapering cleanly
        ribbon.addCurve(
            to: CGPoint(x: s * 0.50, y: s * 0.45),
            control1: CGPoint(x: s * 0.20, y: s * 0.28),
            control2: CGPoint(x: s * 0.38, y: s * 0.27)
        )
        ribbon.addCurve(
            to: CGPoint(x: s * 0.92, y: s * 0.39),
            control1: CGPoint(x: s * 0.64, y: s * 0.61),
            control2: CGPoint(x: s * 0.79, y: s * 0.58)
        )
        // Lower edge sweeping back with organic sable pressure swell
        ribbon.addCurve(
            to: CGPoint(x: s * 0.47, y: s * 0.56),
            control1: CGPoint(x: s * 0.83, y: s * 0.69),
            control2: CGPoint(x: s * 0.62, y: s * 0.73)
        )
        ribbon.addCurve(
            to: CGPoint(x: s * 0.08, y: s * 0.63),
            control1: CGPoint(x: s * 0.35, y: s * 0.42),
            control2: CGPoint(x: s * 0.21, y: s * 0.43)
        )
        ribbon.closeSubpath()

        context.fill(
            ribbon,
            with: .linearGradient(
                Gradient(colors: [
                    palette.stroke.opacity(isActive ? 0.88 : 0.72),
                    palette.waterDeep.opacity(isActive ? 0.96 : 0.82),
                    palette.waterLight.opacity(0.86),
                ]),
                startPoint: CGPoint(x: s * 0.08, y: s * 0.60),
                endPoint: CGPoint(x: s * 0.92, y: s * 0.42)
            )
        )

        // Wet specular sheen gliding along the upper curve
        var sheen = Path()
        sheen.move(to: CGPoint(x: s * 0.16, y: s * 0.53))
        sheen.addCurve(
            to: CGPoint(x: s * 0.48, y: s * 0.46),
            control1: CGPoint(x: s * 0.26, y: s * 0.35),
            control2: CGPoint(x: s * 0.39, y: s * 0.36)
        )
        sheen.addCurve(
            to: CGPoint(x: s * 0.83, y: s * 0.51),
            control1: CGPoint(x: s * 0.60, y: s * 0.59),
            control2: CGPoint(x: s * 0.73, y: s * 0.60)
        )
        context.stroke(
            sheen,
            with: .color(palette.highlight.opacity(0.82)),
            style: StrokeStyle(lineWidth: 0.95 * u, lineCap: .round)
        )

        context.stroke(
            ribbon,
            with: .color(palette.stroke.opacity(0.82)),
            style: StrokeStyle(lineWidth: 0.75 * u, lineCap: .round, lineJoin: .round)
        )
    }

    // MARK: - 10. Dry Hatch (Expressive dry-brush / graphite diagonal zigzag hatch)

    private nonisolated static func drawDryHatch(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        // Primary expressive diagonal zigzag hatch
        var hatch = Path()
        hatch.move(to: CGPoint(x: s * 0.14, y: s * 0.60))
        hatch.addLine(to: CGPoint(x: s * 0.34, y: s * 0.26))
        hatch.addLine(to: CGPoint(x: s * 0.33, y: s * 0.74))
        hatch.addLine(to: CGPoint(x: s * 0.58, y: s * 0.24))
        hatch.addLine(to: CGPoint(x: s * 0.55, y: s * 0.76))
        hatch.addLine(to: CGPoint(x: s * 0.80, y: s * 0.30))
        hatch.addLine(to: CGPoint(x: s * 0.86, y: s * 0.56))

        context.stroke(
            hatch,
            with: .linearGradient(
                Gradient(colors: [
                    palette.stroke.opacity(isActive ? 0.98 : 0.86),
                    palette.waterDeep.opacity(isActive ? 0.96 : 0.76),
                    palette.stroke.opacity(0.84),
                ]),
                startPoint: CGPoint(x: s * 0.14, y: s * 0.74),
                endPoint: CGPoint(x: s * 0.86, y: s * 0.26)
            ),
            style: StrokeStyle(lineWidth: (isActive ? 2.15 : 1.95) * u, lineCap: .round, lineJoin: .round)
        )

        // Subtle crystalline specular highlight along the top diagonal passes
        var topGlint = Path()
        topGlint.move(to: CGPoint(x: s * 0.20, y: s * 0.50))
        topGlint.addLine(to: CGPoint(x: s * 0.33, y: s * 0.28))
        topGlint.move(to: CGPoint(x: s * 0.43, y: s * 0.53))
        topGlint.addLine(to: CGPoint(x: s * 0.56, y: s * 0.28))
        topGlint.move(to: CGPoint(x: s * 0.65, y: s * 0.57))
        topGlint.addLine(to: CGPoint(x: s * 0.79, y: s * 0.33))
        context.stroke(
            topGlint,
            with: .color(palette.highlight.opacity(0.62)),
            style: StrokeStyle(lineWidth: 0.72 * u, lineCap: .round)
        )

        // Dry-tooth broken bristle accents alongside outer strokes
        var tooth = Path()
        tooth.move(to: CGPoint(x: s * 0.18, y: s * 0.74))
        tooth.addLine(to: CGPoint(x: s * 0.24, y: s * 0.64))
        tooth.move(to: CGPoint(x: s * 0.72, y: s * 0.72))
        tooth.addLine(to: CGPoint(x: s * 0.82, y: s * 0.56))
        context.stroke(
            tooth,
            with: .color(palette.secondaryStroke.opacity(0.75)),
            style: StrokeStyle(lineWidth: 1.05 * u, lineCap: .round)
        )
    }

    // MARK: - 11. Expressive Brush (Diagonal sculpted crystal watercolor brush + wash tail)

    private nonisolated static func drawExpressiveBrush(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.15 : 1.0) * u

        // Subtle horizontal watercolor wash flourish trailing beneath the bristle tip
        var tail = Path()
        tail.move(to: CGPoint(x: s * 0.08, y: s * 0.84))
        tail.addQuadCurve(
            to: CGPoint(x: s * 0.44, y: s * 0.74),
            control: CGPoint(x: s * 0.25, y: s * 0.75)
        )
        tail.addQuadCurve(
            to: CGPoint(x: s * 0.08, y: s * 0.84),
            control: CGPoint(x: s * 0.27, y: s * 0.88)
        )
        tail.closeSubpath()
        context.fill(
            tail,
            with: .linearGradient(
                Gradient(colors: [palette.waterLight.opacity(0.18), palette.waterDeep.opacity(0.78)]),
                startPoint: CGPoint(x: s * 0.08, y: s * 0.84),
                endPoint: CGPoint(x: s * 0.44, y: s * 0.74)
            )
        )

        context.drawLayer { layer in
            layer.translateBy(x: s * 0.56, y: s * 0.46)
            layer.rotate(by: .degrees(43))

            // Tapered crystal brush handle (top)
            var handle = Path()
            handle.move(to: CGPoint(x: 0, y: -s * 0.46))
            handle.addCurve(
                to: CGPoint(x: s * 0.088, y: -s * 0.01),
                control1: CGPoint(x: s * 0.055, y: -s * 0.44),
                control2: CGPoint(x: s * 0.095, y: -s * 0.20)
            )
            handle.addLine(to: CGPoint(x: -s * 0.088, y: -s * 0.01))
            handle.addCurve(
                to: CGPoint(x: 0, y: -s * 0.46),
                control1: CGPoint(x: -s * 0.095, y: -s * 0.20),
                control2: CGPoint(x: -s * 0.055, y: -s * 0.44)
            )
            handle.closeSubpath()

            layer.fill(
                handle,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop, palette.glassMid, palette.glassBottom]),
                    startPoint: CGPoint(x: -s * 0.09, y: -s * 0.24),
                    endPoint: CGPoint(x: s * 0.09, y: -s * 0.10)
                )
            )
            layer.stroke(
                handle,
                with: .color(palette.stroke),
                style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
            )

            // Handle specular highlight streak
            var handleGlare = Path()
            handleGlare.move(to: CGPoint(x: -s * 0.025, y: -s * 0.36))
            handleGlare.addLine(to: CGPoint(x: -s * 0.042, y: -s * 0.07))
            layer.stroke(
                handleGlare,
                with: .color(palette.highlight.opacity(0.92)),
                style: StrokeStyle(lineWidth: 0.85 * u, lineCap: .round)
            )

            // Ferrule collar
            let ferruleRect = CGRect(x: -s * 0.092, y: -s * 0.01, width: s * 0.184, height: s * 0.105)
            let ferrulePath = Path(roundedRect: ferruleRect, cornerRadius: s * 0.02)
            layer.fill(
                ferrulePath,
                with: .linearGradient(
                    Gradient(colors: [palette.highlight.opacity(0.86), palette.glassMid, palette.secondaryStroke.opacity(0.45)]),
                    startPoint: CGPoint(x: ferruleRect.minX, y: ferruleRect.midY),
                    endPoint: CGPoint(x: ferruleRect.maxX, y: ferruleRect.midY)
                )
            )
            layer.stroke(ferrulePath, with: .color(palette.stroke), lineWidth: lw * 0.95)

            // Full teardrop sable bristle head loaded with cerulean watercolor
            var bristles = Path()
            bristles.move(to: CGPoint(x: -s * 0.088, y: s * 0.095))
            bristles.addLine(to: CGPoint(x: s * 0.088, y: s * 0.095))
            bristles.addCurve(
                to: CGPoint(x: -s * 0.02, y: s * 0.44),
                control1: CGPoint(x: s * 0.14, y: s * 0.25),
                control2: CGPoint(x: s * 0.06, y: s * 0.39)
            )
            bristles.addCurve(
                to: CGPoint(x: -s * 0.088, y: s * 0.095),
                control1: CGPoint(x: -s * 0.12, y: s * 0.34),
                control2: CGPoint(x: -s * 0.14, y: s * 0.21)
            )
            bristles.closeSubpath()

            layer.fill(
                bristles,
                with: .linearGradient(
                    Gradient(colors: [palette.glassMid, palette.waterLight, palette.waterDeep]),
                    startPoint: CGPoint(x: 0, y: s * 0.095),
                    endPoint: CGPoint(x: 0, y: s * 0.44)
                )
            )

            // Glossy wet bristle specular arc
            var bristleGlint = Path()
            bristleGlint.move(to: CGPoint(x: -s * 0.048, y: s * 0.16))
            bristleGlint.addQuadCurve(
                to: CGPoint(x: -s * 0.036, y: s * 0.32),
                control: CGPoint(x: -s * 0.072, y: s * 0.24)
            )
            layer.stroke(
                bristleGlint,
                with: .color(palette.highlight.opacity(0.90)),
                style: StrokeStyle(lineWidth: 0.85 * u, lineCap: .round)
            )

            layer.stroke(
                bristles,
                with: .color(palette.stroke),
                style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
            )
        }
    }
}

// MARK: - 3D Refractive Crystal Glass Brush-Size Sphere

/// 3D refractive crystal glass orb with crisp top-left specular crescent, subtle lower caustic bounce,
/// and luminous cerulean active ring when `isActive == true`.
struct AquaGlassSizeSphere: View {
    let diameter: CGFloat
    let isActive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    init(diameter: CGFloat, isActive: Bool) {
        self.diameter = diameter
        self.isActive = isActive
    }

    var body: some View {
        let dark = colorScheme == .dark
        let active = isActive
        let highContrast = colorSchemeContrast == .increased

        ZStack {
            // Luminous cerulean active selection halo ring (drawn cleanly outside orb without shifting layout)
            if isActive {
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: dark
                                ? [
                                    Color(.displayP3, red: 0.66, green: 0.90, blue: 1.0, opacity: 0.96),
                                    LiquidGlassTokens.aquaCeruleanDeep.opacity(0.95),
                                ]
                                : [
                                    LiquidGlassTokens.aquaCeruleanLight.opacity(0.95),
                                    LiquidGlassTokens.aquaCeruleanDeep.opacity(0.98),
                                ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: highContrast ? 1.8 : 1.45
                    )
                    .frame(width: diameter + 5.5, height: diameter + 5.5)
                    .shadow(
                        color: LiquidGlassTokens.aquaCeruleanDeep.opacity(dark ? 0.56 : 0.38),
                        radius: 4.5,
                        y: 1
                    )
            }

            // Razor-sharp 3D refractive crystal sphere rendered via Canvas
            Canvas { context, size in
                let d = min(size.width, size.height)
                guard d > 1 else { return }
                let rect = CGRect(
                    x: (size.width - d) * 0.5,
                    y: (size.height - d) * 0.5,
                    width: d,
                    height: d
                )
                let sphere = Path(ellipseIn: rect)

                // 1. Spherical refractive glass body gradient
                let bodyColors: [Color] = if dark {
                    active
                        ? [
                            Color.white.opacity(0.86),
                            Color(.displayP3, red: 0.50, green: 0.82, blue: 0.99, opacity: 0.54),
                            Color(.displayP3, red: 0.16, green: 0.48, blue: 0.78, opacity: 0.66),
                            Color(.displayP3, red: 0.08, green: 0.24, blue: 0.44, opacity: 0.78),
                        ]
                        : [
                            Color.white.opacity(0.72),
                            Color(.displayP3, red: 0.62, green: 0.72, blue: 0.82, opacity: 0.36),
                            Color(.displayP3, red: 0.24, green: 0.32, blue: 0.42, opacity: 0.56),
                            Color(.displayP3, red: 0.12, green: 0.18, blue: 0.26, opacity: 0.70),
                        ]
                } else {
                    active
                        ? [
                            Color.white.opacity(0.98),
                            Color(.displayP3, red: 0.66, green: 0.89, blue: 1.0, opacity: 0.74),
                            Color(.displayP3, red: 0.22, green: 0.58, blue: 0.86, opacity: 0.68),
                            Color(.displayP3, red: 0.12, green: 0.38, blue: 0.64, opacity: 0.76),
                        ]
                        : [
                            Color.white.opacity(0.96),
                            Color(.displayP3, red: 0.80, green: 0.87, blue: 0.93, opacity: 0.66),
                            Color(.displayP3, red: 0.44, green: 0.55, blue: 0.66, opacity: 0.62),
                            Color(.displayP3, red: 0.26, green: 0.36, blue: 0.47, opacity: 0.70),
                        ]
                }

                context.fill(
                    sphere,
                    with: .radialGradient(
                        Gradient(colors: bodyColors),
                        center: CGPoint(x: rect.minX + d * 0.33, y: rect.minY + d * 0.29),
                        startRadius: d * 0.04,
                        endRadius: d * 0.72
                    )
                )

                // 2. Subtle lower-right internal caustic bounce glow
                context.fill(
                    sphere,
                    with: .radialGradient(
                        Gradient(colors: [
                            (active ? LiquidGlassTokens.aquaCeruleanLight : Color.white)
                                .opacity(dark ? (active ? 0.58 : 0.36) : (active ? 0.62 : 0.48)),
                            .clear,
                        ]),
                        center: CGPoint(x: rect.minX + d * 0.68, y: rect.minY + d * 0.74),
                        startRadius: d * 0.02,
                        endRadius: d * 0.38
                    )
                )

                // 3. Crisp top-left curved specular crescent highlight
                context.drawLayer { specLayer in
                    specLayer.translateBy(x: rect.minX + d * 0.32, y: rect.minY + d * 0.28)
                    specLayer.rotate(by: .degrees(-36))
                    let crescentRect = CGRect(x: -d * 0.17, y: -d * 0.095, width: d * 0.34, height: d * 0.19)
                    specLayer.fill(
                        Path(ellipseIn: crescentRect),
                        with: .color(Color.white.opacity(dark ? 0.90 : 0.98))
                    )
                }

                // 4. Tiny sharp secondary pinpoint glint
                let pinR = max(d * 0.055, 0.75)
                let pinRect = CGRect(
                    x: rect.minX + d * 0.24 - pinR,
                    y: rect.minY + d * 0.46 - pinR,
                    width: pinR * 2,
                    height: pinR * 2
                )
                context.fill(Path(ellipseIn: pinRect), with: .color(Color.white.opacity(dark ? 0.70 : 0.88)))

                // 5. Fine Fresnel crystal perimeter rim
                let rimInset: CGFloat = 0.45
                let rimPath = Path(ellipseIn: rect.insetBy(dx: rimInset, dy: rimInset))
                context.stroke(
                    rimPath,
                    with: .linearGradient(
                        Gradient(colors: dark
                            ? [
                                Color.white.opacity(highContrast ? 0.82 : 0.60),
                                Color.white.opacity(0.18),
                                LiquidGlassTokens.aquaCeruleanLight.opacity(active ? 0.68 : 0.28),
                            ]
                            : [
                                Color.white.opacity(0.96),
                                Color(.displayP3, red: 0.24, green: 0.38, blue: 0.52, opacity: highContrast ? 0.55 : 0.36),
                                Color.white.opacity(0.65),
                            ]
                        ),
                        startPoint: CGPoint(x: rect.minX, y: rect.minY),
                        endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                    ),
                    lineWidth: highContrast ? 1.0 : 0.8
                )
            }
            .frame(width: diameter, height: diameter)
            .shadow(
                color: Color.black.opacity(dark ? 0.44 : 0.20),
                radius: max(diameter * 0.18, 2.0),
                y: max(diameter * 0.09, 1.0)
            )
        }
        .frame(width: diameter, height: diameter)
        .scaleEffect(isActive && !reduceMotion ? 1.05 : 1.0)
        .animation(reduceMotion ? .easeOut(duration: 0.10) : LiquidGlassMotion.lensSpring, value: isActive)
        .allowsHitTesting(false)
    }
}
