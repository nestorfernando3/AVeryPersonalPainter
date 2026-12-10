import SwiftUI

// MARK: - AQUA • Atelier Bespoke 3D Sculpted Translucent Aqua-Crystal Iconography

/// 15 bespoke AQUA • Atelier 3D translucent aqua-crystal glass icons for the floating left tool dock
/// and bottom organic molten liquid ribbon.
enum AquaDockIconKind: Sendable {
    case waterDrop, splatterDrops, flatBrush, roundBrush, linerBrush, porousSponge
    case eyedropper, mistSpray, paletteKnife, dynamicsSliders, clearBin
    case waterTumbler, washCurve, dryHatch, expressiveBrush
}

/// Lush 3D translucent aqua-crystal optical shading palette resolved per `(colorScheme, isActive)`.
/// Retains rich glossy crystal volume, icy-sky translucency, cerulean liquid cores, and diamond-white
/// specular catchlights even at rest in both *Claro piedra* (Light) and *Oscuro neutro* (Dark).
private struct AquaIconPalette: Sendable {
    let stroke: Color
    let secondaryStroke: Color
    let glassTop: Color
    let glassMid: Color
    let glassBottom: Color
    let waterLight: Color
    let waterDeep: Color
    let metallicLight: Color
    let metallicDark: Color
    let highlight: Color
    let depthShadow: Color
    let activeGlow: Color

    init(scheme: ColorScheme, isActive: Bool) {
        if scheme == .dark {
            if isActive {
                self.stroke = Color(.displayP3, red: 0.72, green: 0.92, blue: 1.0, opacity: 1.0)
                self.secondaryStroke = Color(.displayP3, red: 0.48, green: 0.80, blue: 0.99, opacity: 0.86)
                self.glassTop = Color.white.opacity(0.68)
                self.glassMid = Color(.displayP3, red: 0.50, green: 0.84, blue: 1.0, opacity: 0.48)
                self.glassBottom = Color(.displayP3, red: 0.18, green: 0.60, blue: 0.96, opacity: 0.56)
                self.waterLight = Color(.displayP3, red: 0.64, green: 0.92, blue: 1.0, opacity: 0.95)
                self.waterDeep = Color(.displayP3, red: 0.20, green: 0.64, blue: 0.98, opacity: 0.98)
                self.metallicLight = Color(.displayP3, red: 0.86, green: 0.94, blue: 1.0, opacity: 0.92)
                self.metallicDark = Color(.displayP3, red: 0.34, green: 0.62, blue: 0.86, opacity: 0.88)
                self.highlight = Color.white.opacity(0.99)
                self.depthShadow = Color.black.opacity(0.46)
                self.activeGlow = Color(.displayP3, red: 0.42, green: 0.84, blue: 1.0, opacity: 0.58)
            } else {
                self.stroke = Color(.displayP3, red: 0.74, green: 0.88, blue: 0.98, opacity: 0.92)
                self.secondaryStroke = Color(.displayP3, red: 0.56, green: 0.76, blue: 0.92, opacity: 0.74)
                self.glassTop = Color.white.opacity(0.52)
                self.glassMid = Color(.displayP3, red: 0.56, green: 0.84, blue: 0.99, opacity: 0.36)
                self.glassBottom = Color(.displayP3, red: 0.24, green: 0.58, blue: 0.88, opacity: 0.44)
                self.waterLight = Color(.displayP3, red: 0.58, green: 0.88, blue: 1.0, opacity: 0.86)
                self.waterDeep = Color(.displayP3, red: 0.22, green: 0.60, blue: 0.92, opacity: 0.92)
                self.metallicLight = Color(.displayP3, red: 0.82, green: 0.90, blue: 0.97, opacity: 0.86)
                self.metallicDark = Color(.displayP3, red: 0.40, green: 0.54, blue: 0.68, opacity: 0.82)
                self.highlight = Color.white.opacity(0.95)
                self.depthShadow = Color.black.opacity(0.42)
                self.activeGlow = .clear
            }
        } else {
            if isActive {
                self.stroke = Color(.displayP3, red: 0.08, green: 0.40, blue: 0.76, opacity: 0.98)
                self.secondaryStroke = Color(.displayP3, red: 0.16, green: 0.52, blue: 0.86, opacity: 0.82)
                self.glassTop = Color.white.opacity(0.96)
                self.glassMid = Color(.displayP3, red: 0.62, green: 0.88, blue: 1.0, opacity: 0.76)
                self.glassBottom = Color(.displayP3, red: 0.20, green: 0.62, blue: 0.94, opacity: 0.68)
                self.waterLight = Color(.displayP3, red: 0.54, green: 0.88, blue: 1.0, opacity: 0.95)
                self.waterDeep = Color(.displayP3, red: 0.11, green: 0.52, blue: 0.88, opacity: 0.97)
                self.metallicLight = Color(.displayP3, red: 0.92, green: 0.97, blue: 1.0, opacity: 0.96)
                self.metallicDark = Color(.displayP3, red: 0.22, green: 0.48, blue: 0.74, opacity: 0.88)
                self.highlight = Color.white.opacity(1.0)
                self.depthShadow = Color(.displayP3, red: 0.10, green: 0.30, blue: 0.54, opacity: 0.28)
                self.activeGlow = Color(.displayP3, red: 0.22, green: 0.64, blue: 0.96, opacity: 0.44)
            } else {
                self.stroke = Color(.displayP3, red: 0.22, green: 0.43, blue: 0.62, opacity: 0.90)
                self.secondaryStroke = Color(.displayP3, red: 0.34, green: 0.55, blue: 0.73, opacity: 0.74)
                self.glassTop = Color.white.opacity(0.94)
                self.glassMid = Color(.displayP3, red: 0.68, green: 0.88, blue: 0.99, opacity: 0.64)
                self.glassBottom = Color(.displayP3, red: 0.34, green: 0.68, blue: 0.92, opacity: 0.52)
                self.waterLight = Color(.displayP3, red: 0.56, green: 0.87, blue: 0.99, opacity: 0.88)
                self.waterDeep = Color(.displayP3, red: 0.18, green: 0.57, blue: 0.88, opacity: 0.92)
                self.metallicLight = Color(.displayP3, red: 0.88, green: 0.93, blue: 0.97, opacity: 0.94)
                self.metallicDark = Color(.displayP3, red: 0.35, green: 0.49, blue: 0.63, opacity: 0.86)
                self.highlight = Color.white.opacity(0.99)
                self.depthShadow = Color(.displayP3, red: 0.16, green: 0.28, blue: 0.40, opacity: 0.22)
                self.activeGlow = .clear
            }
        }
    }
}

/// High-precision bespoke SwiftUI `Canvas` 3D aqua-crystal icon with layered translucent glass fills,
/// luminous cerulean liquid cores, bold white specular catchlights, refined cobalt-steel rims,
/// and subtle grounded depth shadow.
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
                case .flatBrush:
                    Self.drawFlatBrush(in: &layer, s: s, u: u, palette: palette, isActive: active)
                case .roundBrush:
                    Self.drawRoundBrush(in: &layer, s: s, u: u, palette: palette, isActive: active)
                case .linerBrush:
                    Self.drawLinerBrush(in: &layer, s: s, u: u, palette: palette, isActive: active)
                case .porousSponge:
                    Self.drawPorousSponge(in: &layer, s: s, u: u, palette: palette, isActive: active)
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
            color: palette.depthShadow,
            radius: max(size * 0.08, 1.4),
            y: max(size * 0.055, 1.0)
        )
        .shadow(
            color: isActive ? palette.activeGlow : .clear,
            radius: isActive ? 5.0 : 0,
            y: isActive ? 0.5 : 0
        )
        .allowsHitTesting(false)
    }

    // MARK: - Shared 3D Crystal Primitives

    private nonisolated static func dropletPath(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let midX = rect.midX
        let waistY = rect.minY + h * 0.64

        var path = Path()
        path.move(to: CGPoint(x: midX, y: rect.minY))
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: waistY),
            control1: CGPoint(x: midX + w * 0.06, y: rect.minY + h * 0.16),
            control2: CGPoint(x: rect.maxX, y: rect.minY + h * 0.40)
        )
        path.addCurve(
            to: CGPoint(x: midX, y: rect.maxY),
            control1: CGPoint(x: rect.maxX, y: rect.minY + h * 0.85),
            control2: CGPoint(x: midX + w * 0.29, y: rect.maxY)
        )
        path.addCurve(
            to: CGPoint(x: rect.minX, y: waistY),
            control1: CGPoint(x: midX - w * 0.29, y: rect.maxY),
            control2: CGPoint(x: rect.minX, y: rect.minY + h * 0.85)
        )
        path.addCurve(
            to: CGPoint(x: midX, y: rect.minY),
            control1: CGPoint(x: rect.minX, y: rect.minY + h * 0.40),
            control2: CGPoint(x: midX - w * 0.06, y: rect.minY + h * 0.16)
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

        // 1. Sculpted translucent ice-aqua crystal body
        context.fill(
            path,
            with: .linearGradient(
                Gradient(colors: [
                    palette.glassTop,
                    palette.glassMid,
                    palette.waterLight.opacity(0.84),
                    palette.waterDeep.opacity(0.72),
                ]),
                startPoint: CGPoint(x: rect.minX + rect.width * 0.18, y: rect.minY),
                endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
            )
        )

        // 2. Deep luminous cerulean internal caustic pool in lower belly
        context.fill(
            path,
            with: .radialGradient(
                Gradient(colors: [
                    palette.highlight.opacity(0.55),
                    palette.waterLight.opacity(0.72),
                    palette.waterDeep.opacity(0.68),
                    .clear,
                ]),
                center: CGPoint(x: rect.midX + rect.width * 0.06, y: rect.minY + rect.height * 0.76),
                startRadius: 0.4,
                endRadius: rect.width * 0.56
            )
        )

        // 3. Lower-right internal crystal rim bounce arc
        var bounce = Path()
        bounce.move(to: CGPoint(x: rect.minX + rect.width * 0.44, y: rect.minY + rect.height * 0.90))
        bounce.addQuadCurve(
            to: CGPoint(x: rect.minX + rect.width * 0.83, y: rect.minY + rect.height * 0.67),
            control: CGPoint(x: rect.minX + rect.width * 0.78, y: rect.minY + rect.height * 0.89)
        )
        context.stroke(
            bounce,
            with: .color(palette.highlight.opacity(0.82)),
            style: StrokeStyle(lineWidth: max(strokeWidth * 0.95, 0.85), lineCap: .round)
        )

        // 4. Dramatic curved white specular catchlight arc along upper-left shoulder
        var gleam = Path()
        gleam.move(to: CGPoint(x: rect.minX + rect.width * 0.36, y: rect.minY + rect.height * 0.33))
        gleam.addQuadCurve(
            to: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.64),
            control: CGPoint(x: rect.minX + rect.width * 0.20, y: rect.minY + rect.height * 0.49)
        )
        context.stroke(
            gleam,
            with: .color(palette.highlight),
            style: StrokeStyle(lineWidth: max(strokeWidth * 1.4, 1.25), lineCap: .round)
        )

        // 5. Crisp pinpoint sparkle dot below specular arc
        let dotR = max(rect.width * 0.082, 0.8)
        let dotRect = CGRect(
            x: rect.minX + rect.width * 0.31 - dotR,
            y: rect.minY + rect.height * 0.76 - dotR,
            width: dotR * 2,
            height: dotR * 2
        )
        context.fill(Path(ellipseIn: dotRect), with: .color(palette.highlight.opacity(0.95)))

        // 6. Refined cobalt-steel crystal contour
        context.stroke(
            path,
            with: .linearGradient(
                Gradient(colors: [palette.highlight.opacity(0.75), palette.stroke, palette.waterDeep.opacity(0.92)]),
                startPoint: CGPoint(x: rect.minX, y: rect.minY),
                endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
            ),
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
        let dropRect = CGRect(x: s * 0.18, y: s * 0.06, width: s * 0.64, height: s * 0.88)
        renderCrystalDroplet(in: &context, rect: dropRect, strokeWidth: (isActive ? 1.2 : 1.05) * u, palette: palette)
    }

    // MARK: - 2. Splatter Drops (3 glossy 3D crystal aqua droplets)

    private nonisolated static func drawSplatterDrops(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.12 : 0.98) * u

        // Primary large lower-left 3D crystal droplet
        let mainRect = CGRect(x: s * 0.10, y: s * 0.31, width: s * 0.46, height: s * 0.62)
        renderCrystalDroplet(in: &context, rect: mainRect, strokeWidth: lw, palette: palette)

        // Secondary medium upper-right droplet
        let topRect = CGRect(x: s * 0.54, y: s * 0.07, width: s * 0.33, height: s * 0.44)
        renderCrystalDroplet(in: &context, rect: topRect, strokeWidth: lw * 0.92, palette: palette)

        // Third sparkling 3D crystal micro-bead on lower-right
        let beadRect = CGRect(x: s * 0.63, y: s * 0.57, width: s * 0.24, height: s * 0.24)
        let beadPath = Path(ellipseIn: beadRect)
        context.fill(
            beadPath,
            with: .radialGradient(
                Gradient(colors: [
                    palette.highlight,
                    palette.waterLight,
                    palette.waterDeep.opacity(0.86),
                ]),
                center: CGPoint(x: beadRect.minX + beadRect.width * 0.34, y: beadRect.minY + beadRect.height * 0.30),
                startRadius: 0.3,
                endRadius: beadRect.width * 0.72
            )
        )
        let glintR = beadRect.width * 0.18
        let glintRect = CGRect(
            x: beadRect.minX + beadRect.width * 0.28 - glintR * 0.5,
            y: beadRect.minY + beadRect.height * 0.26 - glintR * 0.5,
            width: glintR,
            height: glintR
        )
        context.fill(Path(ellipseIn: glintRect), with: .color(palette.highlight))
        context.stroke(beadPath, with: .color(palette.stroke), lineWidth: lw * 0.85)
    }

    // MARK: - 3. Flat Brush (45° sculpted crystal glass handle + silver ferrule + wide wet bristles)

    private nonisolated static func drawFlatBrush(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.12 : 0.98) * u

        context.drawLayer { layer in
            layer.translateBy(x: s * 0.50, y: s * 0.50)
            layer.rotate(by: .degrees(44))

            // Sculpted clear-glass handle (upper-right)
            var handle = Path()
            handle.move(to: CGPoint(x: 0, y: -s * 0.48))
            handle.addCurve(
                to: CGPoint(x: s * 0.088, y: -s * 0.06),
                control1: CGPoint(x: s * 0.062, y: -s * 0.46),
                control2: CGPoint(x: s * 0.098, y: -s * 0.24)
            )
            handle.addLine(to: CGPoint(x: -s * 0.088, y: -s * 0.06))
            handle.addCurve(
                to: CGPoint(x: 0, y: -s * 0.48),
                control1: CGPoint(x: -s * 0.098, y: -s * 0.24),
                control2: CGPoint(x: -s * 0.062, y: -s * 0.46)
            )
            handle.closeSubpath()

            layer.fill(
                handle,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop, palette.glassMid, palette.glassBottom]),
                    startPoint: CGPoint(x: -s * 0.09, y: -s * 0.28),
                    endPoint: CGPoint(x: s * 0.09, y: -s * 0.16)
                )
            )
            var handleGlare = Path()
            handleGlare.move(to: CGPoint(x: -s * 0.025, y: -s * 0.39))
            handleGlare.addLine(to: CGPoint(x: -s * 0.044, y: -s * 0.11))
            layer.stroke(
                handleGlare,
                with: .color(palette.highlight),
                style: StrokeStyle(lineWidth: 0.95 * u, lineCap: .round)
            )
            layer.stroke(handle, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))

            // Flared gleaming silver-ice crimped ferrule
            var ferrule = Path()
            ferrule.move(to: CGPoint(x: -s * 0.092, y: -s * 0.06))
            ferrule.addLine(to: CGPoint(x: s * 0.092, y: -s * 0.06))
            ferrule.addLine(to: CGPoint(x: s * 0.155, y: s * 0.12))
            ferrule.addLine(to: CGPoint(x: -s * 0.155, y: s * 0.12))
            ferrule.closeSubpath()

            layer.fill(
                ferrule,
                with: .linearGradient(
                    Gradient(colors: [palette.highlight, palette.metallicLight, palette.glassMid, palette.metallicDark]),
                    startPoint: CGPoint(x: -s * 0.15, y: s * 0.03),
                    endPoint: CGPoint(x: s * 0.15, y: s * 0.03)
                )
            )
            var crimp = Path()
            crimp.move(to: CGPoint(x: -s * 0.108, y: s * 0.025))
            crimp.addLine(to: CGPoint(x: s * 0.108, y: s * 0.025))
            layer.stroke(crimp, with: .color(palette.secondaryStroke.opacity(0.65)), lineWidth: 0.65 * u)
            layer.stroke(ferrule, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw * 0.95, lineCap: .round, lineJoin: .round))

            // Wide chiseled translucent aqua-tinted wet bristles (lower-left)
            var bristles = Path()
            bristles.move(to: CGPoint(x: -s * 0.155, y: s * 0.12))
            bristles.addLine(to: CGPoint(x: s * 0.155, y: s * 0.12))
            bristles.addLine(to: CGPoint(x: s * 0.185, y: s * 0.39))
            bristles.addQuadCurve(to: CGPoint(x: s * 0.125, y: s * 0.445), control: CGPoint(x: s * 0.18, y: s * 0.445))
            bristles.addLine(to: CGPoint(x: -s * 0.125, y: s * 0.445))
            bristles.addQuadCurve(to: CGPoint(x: -s * 0.185, y: s * 0.39), control: CGPoint(x: -s * 0.18, y: s * 0.445))
            bristles.closeSubpath()

            layer.fill(
                bristles,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop.opacity(0.85), palette.waterLight, palette.waterDeep]),
                    startPoint: CGPoint(x: -s * 0.06, y: s * 0.12),
                    endPoint: CGPoint(x: s * 0.08, y: s * 0.45)
                )
            )

            // Delicate glossy bristle striations & wet sheen
            let striationOffsets: [CGFloat] = [-0.08, 0.0, 0.08]
            for ox in striationOffsets {
                var hair = Path()
                hair.move(to: CGPoint(x: s * ox, y: s * 0.16))
                hair.addLine(to: CGPoint(x: s * ox * 1.15, y: s * 0.41))
                layer.stroke(
                    hair,
                    with: .color(ox < 0 ? palette.highlight.opacity(0.85) : palette.secondaryStroke.opacity(0.42)),
                    style: StrokeStyle(lineWidth: (ox < 0 ? 0.9 : 0.65) * u, lineCap: .round)
                )
            }

            layer.stroke(bristles, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
        }
    }

    // MARK: - 4. Round Brush (45° sculpted crystal watercolor brush with glassy cerulean pointed tip)

    private nonisolated static func drawRoundBrush(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.12 : 0.98) * u

        context.drawLayer { layer in
            layer.translateBy(x: s * 0.50, y: s * 0.50)
            layer.rotate(by: .degrees(44))

            // Sculpted tapered crystal handle
            var handle = Path()
            handle.move(to: CGPoint(x: 0, y: -s * 0.49))
            handle.addCurve(
                to: CGPoint(x: s * 0.082, y: -s * 0.04),
                control1: CGPoint(x: s * 0.055, y: -s * 0.46),
                control2: CGPoint(x: s * 0.095, y: -s * 0.22)
            )
            handle.addLine(to: CGPoint(x: -s * 0.082, y: -s * 0.04))
            handle.addCurve(
                to: CGPoint(x: 0, y: -s * 0.49),
                control1: CGPoint(x: -s * 0.095, y: -s * 0.22),
                control2: CGPoint(x: -s * 0.055, y: -s * 0.46)
            )
            handle.closeSubpath()

            layer.fill(
                handle,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop, palette.glassMid, palette.glassBottom]),
                    startPoint: CGPoint(x: -s * 0.085, y: -s * 0.26),
                    endPoint: CGPoint(x: s * 0.085, y: -s * 0.14)
                )
            )
            var glare = Path()
            glare.move(to: CGPoint(x: -s * 0.022, y: -s * 0.39))
            glare.addLine(to: CGPoint(x: -s * 0.038, y: -s * 0.09))
            layer.stroke(glare, with: .color(palette.highlight), style: StrokeStyle(lineWidth: 0.95 * u, lineCap: .round))
            layer.stroke(handle, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))

            // Silver-ice metallic ferrule
            let ferruleRect = CGRect(x: -s * 0.086, y: -s * 0.04, width: s * 0.172, height: s * 0.13)
            let ferrulePath = Path(roundedRect: ferruleRect, cornerRadius: s * 0.02)
            layer.fill(
                ferrulePath,
                with: .linearGradient(
                    Gradient(colors: [palette.highlight, palette.metallicLight, palette.glassMid, palette.metallicDark]),
                    startPoint: CGPoint(x: ferruleRect.minX, y: ferruleRect.midY),
                    endPoint: CGPoint(x: ferruleRect.maxX, y: ferruleRect.midY)
                )
            )
            layer.stroke(ferrulePath, with: .color(palette.stroke), lineWidth: lw * 0.95)

            // Plump tapered teardrop watercolor bristle tip loaded with cerulean water
            var tip = Path()
            tip.move(to: CGPoint(x: -s * 0.084, y: s * 0.09))
            tip.addLine(to: CGPoint(x: s * 0.084, y: s * 0.09))
            tip.addCurve(
                to: CGPoint(x: 0, y: s * 0.48),
                control1: CGPoint(x: s * 0.135, y: s * 0.25),
                control2: CGPoint(x: s * 0.055, y: s * 0.39)
            )
            tip.addCurve(
                to: CGPoint(x: -s * 0.084, y: s * 0.09),
                control1: CGPoint(x: -s * 0.055, y: s * 0.39),
                control2: CGPoint(x: -s * 0.135, y: s * 0.25)
            )
            tip.closeSubpath()

            layer.fill(
                tip,
                with: .linearGradient(
                    Gradient(colors: [palette.glassMid, palette.waterLight, palette.waterDeep]),
                    startPoint: CGPoint(x: -s * 0.04, y: s * 0.10),
                    endPoint: CGPoint(x: s * 0.04, y: s * 0.48)
                )
            )

            // Glossy wet curved specular highlight on left bristle belly
            var tipGlint = Path()
            tipGlint.move(to: CGPoint(x: -s * 0.046, y: s * 0.15))
            tipGlint.addQuadCurve(
                to: CGPoint(x: -s * 0.025, y: s * 0.34),
                control: CGPoint(x: -s * 0.076, y: s * 0.24)
            )
            layer.stroke(tipGlint, with: .color(palette.highlight), style: StrokeStyle(lineWidth: 1.0 * u, lineCap: .round))
            layer.stroke(tip, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
        }
    }

    // MARK: - 5. Liner Brush (Sleek slender 45° fine crystal rigger/detail brush with elongated aqua filament)

    private nonisolated static func drawLinerBrush(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.08 : 0.94) * u

        context.drawLayer { layer in
            layer.translateBy(x: s * 0.50, y: s * 0.50)
            layer.rotate(by: .degrees(44))

            // Slender delicate crystal rigger handle
            var handle = Path()
            handle.move(to: CGPoint(x: 0, y: -s * 0.50))
            handle.addCurve(
                to: CGPoint(x: s * 0.052, y: -s * 0.08),
                control1: CGPoint(x: s * 0.038, y: -s * 0.46),
                control2: CGPoint(x: s * 0.062, y: -s * 0.24)
            )
            handle.addLine(to: CGPoint(x: -s * 0.052, y: -s * 0.08))
            handle.addCurve(
                to: CGPoint(x: 0, y: -s * 0.50),
                control1: CGPoint(x: -s * 0.062, y: -s * 0.24),
                control2: CGPoint(x: -s * 0.038, y: -s * 0.46)
            )
            handle.closeSubpath()

            layer.fill(
                handle,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop, palette.glassMid, palette.glassBottom]),
                    startPoint: CGPoint(x: -s * 0.055, y: -s * 0.28),
                    endPoint: CGPoint(x: s * 0.055, y: -s * 0.16)
                )
            )
            var glare = Path()
            glare.move(to: CGPoint(x: -s * 0.015, y: -s * 0.41))
            glare.addLine(to: CGPoint(x: -s * 0.022, y: -s * 0.12))
            layer.stroke(glare, with: .color(palette.highlight), style: StrokeStyle(lineWidth: 0.8 * u, lineCap: .round))
            layer.stroke(handle, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))

            // Slim silver-ice micro-ferrule collar
            let ferruleRect = CGRect(x: -s * 0.056, y: -s * 0.08, width: s * 0.112, height: s * 0.125)
            let ferrulePath = Path(roundedRect: ferruleRect, cornerRadius: s * 0.018)
            layer.fill(
                ferrulePath,
                with: .linearGradient(
                    Gradient(colors: [palette.highlight, palette.metallicLight, palette.metallicDark]),
                    startPoint: CGPoint(x: ferruleRect.minX, y: ferruleRect.midY),
                    endPoint: CGPoint(x: ferruleRect.maxX, y: ferruleRect.midY)
                )
            )
            layer.stroke(ferrulePath, with: .color(palette.stroke), lineWidth: lw * 0.92)

            // Elongated, razor-fine gently curving luminous aqua rigger filament
            var filament = Path()
            filament.move(to: CGPoint(x: -s * 0.052, y: s * 0.045))
            filament.addLine(to: CGPoint(x: s * 0.052, y: s * 0.045))
            filament.addCurve(
                to: CGPoint(x: -s * 0.015, y: s * 0.50),
                control1: CGPoint(x: s * 0.064, y: s * 0.22),
                control2: CGPoint(x: s * 0.028, y: s * 0.39)
            )
            filament.addCurve(
                to: CGPoint(x: -s * 0.052, y: s * 0.045),
                control1: CGPoint(x: -s * 0.050, y: s * 0.36),
                control2: CGPoint(x: -s * 0.068, y: s * 0.20)
            )
            filament.closeSubpath()

            layer.fill(
                filament,
                with: .linearGradient(
                    Gradient(colors: [palette.waterLight, palette.waterDeep, palette.stroke]),
                    startPoint: CGPoint(x: 0, y: s * 0.05),
                    endPoint: CGPoint(x: 0, y: s * 0.50)
                )
            )

            // Crisp luminous highlight thread along the elongated tip
            var tipGlint = Path()
            tipGlint.move(to: CGPoint(x: -s * 0.022, y: s * 0.10))
            tipGlint.addQuadCurve(
                to: CGPoint(x: -s * 0.018, y: s * 0.36),
                control: CGPoint(x: -s * 0.036, y: s * 0.23)
            )
            layer.stroke(tipGlint, with: .color(palette.highlight), style: StrokeStyle(lineWidth: 0.78 * u, lineCap: .round))
            layer.stroke(filament, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw * 0.94, lineCap: .round, lineJoin: .round))
        }
    }

    // MARK: - 6. Porous Sponge (Plush 3D sculpted translucent aqua sea sponge with concave glass pores)

    private nonisolated static func spongeSilhouette(in rect: CGRect) -> Path {
        let x0 = rect.minX
        let y0 = rect.minY
        let w = rect.width
        let h = rect.height

        var p = Path()
        p.move(to: CGPoint(x: x0 + w * 0.14, y: y0 + h * 0.22))
        // Bumpy scalloped upper crest
        p.addCurve(
            to: CGPoint(x: x0 + w * 0.44, y: y0 + h * 0.06),
            control1: CGPoint(x: x0 + w * 0.22, y: y0 + h * 0.02),
            control2: CGPoint(x: x0 + w * 0.35, y: y0 + h * 0.02)
        )
        p.addCurve(
            to: CGPoint(x: x0 + w * 0.78, y: y0 + h * 0.12),
            control1: CGPoint(x: x0 + w * 0.56, y: y0 + h * 0.09),
            control2: CGPoint(x: x0 + w * 0.68, y: y0 + h * 0.01)
        )
        // Right pillowy organic cheek
        p.addCurve(
            to: CGPoint(x: x0 + w * 0.96, y: y0 + h * 0.56),
            control1: CGPoint(x: x0 + w * 0.96, y: y0 + h * 0.20),
            control2: CGPoint(x: x0 + w * 1.02, y: y0 + h * 0.40)
        )
        // Lower scalloped belly
        p.addCurve(
            to: CGPoint(x: x0 + w * 0.56, y: y0 + h * 0.95),
            control1: CGPoint(x: x0 + w * 0.90, y: y0 + h * 0.84),
            control2: CGPoint(x: x0 + w * 0.72, y: y0 + h * 0.98)
        )
        p.addCurve(
            to: CGPoint(x: x0 + w * 0.12, y: y0 + h * 0.80),
            control1: CGPoint(x: x0 + w * 0.38, y: y0 + h * 0.92),
            control2: CGPoint(x: x0 + w * 0.20, y: y0 + h * 0.96)
        )
        // Left soft cushion curve back to start
        p.addCurve(
            to: CGPoint(x: x0 + w * 0.14, y: y0 + h * 0.22),
            control1: CGPoint(x: x0 + w * 0.01, y: y0 + h * 0.62),
            control2: CGPoint(x: x0 + w * 0.02, y: y0 + h * 0.38)
        )
        p.closeSubpath()
        return p
    }

    private nonisolated static func drawPorousSponge(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.12 : 0.98) * u

        context.drawLayer { layer in
            layer.translateBy(x: s * 0.50, y: s * 0.50)
            layer.rotate(by: .degrees(-26))

            // 1. Extruded 3D cushion underside thickness
            let baseRect = CGRect(x: -s * 0.39, y: -s * 0.21, width: s * 0.80, height: s * 0.54)
            let basePath = spongeSilhouette(in: baseRect)
            layer.fill(
                basePath,
                with: .linearGradient(
                    Gradient(colors: [palette.waterLight.opacity(0.84), palette.waterDeep.opacity(0.92)]),
                    startPoint: CGPoint(x: baseRect.minX, y: baseRect.minY),
                    endPoint: CGPoint(x: baseRect.maxX, y: baseRect.maxY)
                )
            )
            layer.stroke(basePath, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))

            // 2. Plush elevated translucent icy-aqua top sponge cushion
            let topRect = CGRect(x: -s * 0.41, y: -s * 0.30, width: s * 0.79, height: s * 0.50)
            let topPath = spongeSilhouette(in: topRect)
            layer.fill(
                topPath,
                with: .linearGradient(
                    Gradient(colors: [
                        palette.glassTop,
                        palette.glassMid,
                        palette.waterLight.opacity(0.84),
                    ]),
                    startPoint: CGPoint(x: topRect.minX + topRect.width * 0.2, y: topRect.minY),
                    endPoint: CGPoint(x: topRect.maxX, y: topRect.maxY)
                )
            )

            // Glossy curved upper specular rim along bumpy crown
            var crownGlare = Path()
            crownGlare.move(to: CGPoint(x: topRect.minX + topRect.width * 0.16, y: topRect.minY + topRect.height * 0.22))
            crownGlare.addQuadCurve(
                to: CGPoint(x: topRect.minX + topRect.width * 0.72, y: topRect.minY + topRect.height * 0.14),
                control: CGPoint(x: topRect.minX + topRect.width * 0.44, y: topRect.minY + topRect.height * 0.04)
            )
            layer.stroke(crownGlare, with: .color(palette.highlight), style: StrokeStyle(lineWidth: 1.15 * u, lineCap: .round))

            // 3. Delicate concave translucent glass pores with recessed cerulean shadow + bright white lower lip
            let pores: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (0.24, 0.36, 0.11, 0.09),
                (0.45, 0.28, 0.085, 0.075),
                (0.67, 0.34, 0.12, 0.095),
                (0.36, 0.62, 0.115, 0.09),
                (0.58, 0.66, 0.09, 0.078),
                (0.79, 0.58, 0.08, 0.075),
                (0.21, 0.66, 0.072, 0.068),
            ]
            for (px, py, pw, ph) in pores {
                let pr = CGRect(
                    x: topRect.minX + topRect.width * px - s * pw * 0.5,
                    y: topRect.minY + topRect.height * py - s * ph * 0.5,
                    width: s * pw,
                    height: s * ph
                )
                let porePath = Path(ellipseIn: pr)
                layer.fill(
                    porePath,
                    with: .linearGradient(
                        Gradient(colors: [palette.waterDeep.opacity(0.62), palette.waterLight.opacity(0.32)]),
                        startPoint: CGPoint(x: pr.minX, y: pr.minY),
                        endPoint: CGPoint(x: pr.maxX, y: pr.maxY)
                    )
                )
                // Bright recessed lower-right crystal pore rim
                layer.stroke(
                    porePath,
                    with: .linearGradient(
                        Gradient(colors: [palette.secondaryStroke.opacity(0.68), palette.highlight.opacity(0.92)]),
                        startPoint: CGPoint(x: pr.minX, y: pr.minY),
                        endPoint: CGPoint(x: pr.maxX, y: pr.maxY)
                    ),
                    lineWidth: 0.65 * u
                )
            }

            layer.stroke(topPath, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw * 0.96, lineCap: .round, lineJoin: .round))
        }
    }

    // MARK: - 7. Eyedropper (Glossy 45° clear-glass pipette with sculpted aqua bulb & liquid tip)

    private nonisolated static func drawEyedropper(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.15 : 1.0) * u

        context.drawLayer { layer in
            layer.translateBy(x: s * 0.51, y: s * 0.49)
            layer.rotate(by: .degrees(45))

            // Sculpted plump translucent aqua-glass bulb (upper-right)
            let bulbRect = CGRect(x: -s * 0.125, y: -s * 0.46, width: s * 0.25, height: s * 0.30)
            let bulbPath = Path(roundedRect: bulbRect, cornerRadius: s * 0.125)
            layer.fill(
                bulbPath,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop, palette.waterLight, palette.waterDeep]),
                    startPoint: CGPoint(x: bulbRect.minX, y: bulbRect.minY),
                    endPoint: CGPoint(x: bulbRect.maxX, y: bulbRect.maxY)
                )
            )
            layer.stroke(bulbPath, with: .color(palette.stroke), lineWidth: lw)

            // Beveled crystal glass flange collar
            let collarRect = CGRect(x: -s * 0.175, y: -s * 0.185, width: s * 0.35, height: s * 0.08)
            let collarPath = Path(roundedRect: collarRect, cornerRadius: s * 0.04)
            layer.fill(
                collarPath,
                with: .linearGradient(
                    Gradient(colors: [palette.highlight, palette.metallicLight, palette.glassBottom]),
                    startPoint: CGPoint(x: collarRect.minX, y: collarRect.midY),
                    endPoint: CGPoint(x: collarRect.maxX, y: collarRect.midY)
                )
            )
            layer.stroke(collarPath, with: .color(palette.stroke), lineWidth: lw * 0.95)

            // Tapered clear-glass pipette tube
            var tube = Path()
            tube.move(to: CGPoint(x: -s * 0.085, y: -s * 0.105))
            tube.addLine(to: CGPoint(x: s * 0.085, y: -s * 0.105))
            tube.addLine(to: CGPoint(x: s * 0.072, y: s * 0.22))
            tube.addLine(to: CGPoint(x: s * 0.025, y: s * 0.38))
            tube.addQuadCurve(
                to: CGPoint(x: -s * 0.025, y: s * 0.38),
                control: CGPoint(x: 0, y: s * 0.41)
            )
            tube.addLine(to: CGPoint(x: -s * 0.072, y: s * 0.22))
            tube.closeSubpath()

            layer.fill(
                tube,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop, palette.glassMid, palette.glassBottom.opacity(0.65)]),
                    startPoint: CGPoint(x: -s * 0.085, y: 0),
                    endPoint: CGPoint(x: s * 0.085, y: 0)
                )
            )

            // Luminous cerulean liquid filling lower half of clear glass tube
            layer.drawLayer { liquidLayer in
                liquidLayer.clip(to: tube)
                let liquidRect = CGRect(x: -s * 0.10, y: s * 0.06, width: s * 0.20, height: s * 0.36)
                liquidLayer.fill(
                    Path(liquidRect),
                    with: .linearGradient(
                        Gradient(colors: [palette.waterLight, palette.waterDeep]),
                        startPoint: CGPoint(x: 0, y: s * 0.06),
                        endPoint: CGPoint(x: 0, y: s * 0.40)
                    )
                )
                // Bright meniscus line inside glass pipette
                var men = Path()
                men.move(to: CGPoint(x: -s * 0.08, y: s * 0.065))
                men.addLine(to: CGPoint(x: s * 0.08, y: s * 0.065))
                liquidLayer.stroke(men, with: .color(palette.highlight), lineWidth: 0.85 * u)
            }

            // Bold specular glass streak running down left side of bulb & tube
            var glare = Path()
            glare.move(to: CGPoint(x: -s * 0.052, y: -s * 0.39))
            glare.addLine(to: CGPoint(x: -s * 0.052, y: -s * 0.23))
            glare.move(to: CGPoint(x: -s * 0.040, y: -s * 0.05))
            glare.addLine(to: CGPoint(x: -s * 0.034, y: s * 0.21))
            layer.stroke(
                glare,
                with: .color(palette.highlight),
                style: StrokeStyle(lineWidth: 1.0 * u, lineCap: .round)
            )

            layer.stroke(
                tube,
                with: .color(palette.stroke),
                style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
            )
        }

        // Glistening 3D micro-droplet suspended off lower-left pipette tip
        let tipDrop = CGRect(x: s * 0.07, y: s * 0.77, width: s * 0.14, height: s * 0.18)
        renderCrystalDroplet(in: &context, rect: tipDrop, strokeWidth: 0.72 * u, palette: palette)
    }

    // MARK: - 8. Mist Spray (Sculpted 3D translucent crystal mist bottle + trigger + sparkling droplets)

    private nonisolated static func drawMistSpray(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.15 : 1.0) * u

        // Sculpted 3D crystal atomizer bottle body
        var bodyPath = Path()
        bodyPath.move(to: CGPoint(x: s * 0.30, y: s * 0.32))
        bodyPath.addLine(to: CGPoint(x: s * 0.48, y: s * 0.32))
        bodyPath.addQuadCurve(to: CGPoint(x: s * 0.62, y: s * 0.44), control: CGPoint(x: s * 0.62, y: s * 0.34))
        bodyPath.addLine(to: CGPoint(x: s * 0.62, y: s * 0.84))
        bodyPath.addQuadCurve(to: CGPoint(x: s * 0.54, y: s * 0.92), control: CGPoint(x: s * 0.62, y: s * 0.92))
        bodyPath.addLine(to: CGPoint(x: s * 0.24, y: s * 0.92))
        bodyPath.addQuadCurve(to: CGPoint(x: s * 0.16, y: s * 0.84), control: CGPoint(x: s * 0.16, y: s * 0.92))
        bodyPath.addLine(to: CGPoint(x: s * 0.16, y: s * 0.44))
        bodyPath.addQuadCurve(to: CGPoint(x: s * 0.30, y: s * 0.32), control: CGPoint(x: s * 0.16, y: s * 0.34))
        bodyPath.closeSubpath()

        context.fill(
            bodyPath,
            with: .linearGradient(
                Gradient(colors: [palette.glassTop, palette.glassMid, palette.glassBottom]),
                startPoint: CGPoint(x: s * 0.16, y: s * 0.32),
                endPoint: CGPoint(x: s * 0.62, y: s * 0.92)
            )
        )

        // Glowing cerulean liquid rippling inside lower bottle + thick glass base refraction
        context.drawLayer { waterLayer in
            waterLayer.clip(to: bodyPath)
            var water = Path()
            water.move(to: CGPoint(x: s * 0.14, y: s * 0.56))
            water.addCurve(
                to: CGPoint(x: s * 0.64, y: s * 0.55),
                control1: CGPoint(x: s * 0.30, y: s * 0.62),
                control2: CGPoint(x: s * 0.48, y: s * 0.50)
            )
            water.addLine(to: CGPoint(x: s * 0.64, y: s * 0.86))
            water.addLine(to: CGPoint(x: s * 0.14, y: s * 0.86))
            water.closeSubpath()

            waterLayer.fill(
                water,
                with: .linearGradient(
                    Gradient(colors: [palette.waterLight, palette.waterDeep]),
                    startPoint: CGPoint(x: s * 0.39, y: s * 0.54),
                    endPoint: CGPoint(x: s * 0.39, y: s * 0.88)
                )
            )

            // Shimmering white wave meniscus line
            var men = Path()
            men.move(to: CGPoint(x: s * 0.18, y: s * 0.56))
            men.addCurve(
                to: CGPoint(x: s * 0.60, y: s * 0.55),
                control1: CGPoint(x: s * 0.31, y: s * 0.61),
                control2: CGPoint(x: s * 0.47, y: s * 0.51)
            )
            waterLayer.stroke(men, with: .color(palette.highlight.opacity(0.92)), style: StrokeStyle(lineWidth: 0.95 * u, lineCap: .round))

            // Optical crystal glass base slab
            let baseSlab = CGRect(x: s * 0.18, y: s * 0.85, width: s * 0.42, height: s * 0.08)
            waterLayer.fill(
                Path(baseSlab),
                with: .linearGradient(
                    Gradient(colors: [palette.highlight.opacity(0.82), palette.waterLight.opacity(0.45)]),
                    startPoint: CGPoint(x: s * 0.39, y: s * 0.85),
                    endPoint: CGPoint(x: s * 0.39, y: s * 0.92)
                )
            )
        }

        // Translucent internal dip tube
        var straw = Path()
        straw.move(to: CGPoint(x: s * 0.39, y: s * 0.33))
        straw.addLine(to: CGPoint(x: s * 0.33, y: s * 0.85))
        context.stroke(
            straw,
            with: .color(palette.secondaryStroke.opacity(0.70)),
            style: StrokeStyle(lineWidth: 0.78 * u, lineCap: .round)
        )

        // Bold left wall vertical crystal reflection strip
        var wallGlare = Path()
        wallGlare.move(to: CGPoint(x: s * 0.23, y: s * 0.46))
        wallGlare.addLine(to: CGPoint(x: s * 0.23, y: s * 0.82))
        context.stroke(
            wallGlare,
            with: .color(palette.highlight),
            style: StrokeStyle(lineWidth: 1.2 * u, lineCap: .round)
        )

        context.stroke(bodyPath, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))

        // Crystal neck collar & sculpted spray trigger head
        let neckRect = CGRect(x: s * 0.31, y: s * 0.23, width: s * 0.16, height: s * 0.095)
        let neckPath = Path(roundedRect: neckRect, cornerRadius: s * 0.025)
        context.fill(
            neckPath,
            with: .linearGradient(
                Gradient(colors: [palette.highlight, palette.glassMid, palette.metallicDark]),
                startPoint: CGPoint(x: neckRect.minX, y: neckRect.midY),
                endPoint: CGPoint(x: neckRect.maxX, y: neckRect.midY)
            )
        )
        context.stroke(neckPath, with: .color(palette.stroke), lineWidth: lw * 0.92)

        // Trigger lever angling below nozzle
        var trigger = Path()
        trigger.move(to: CGPoint(x: s * 0.49, y: s * 0.22))
        trigger.addQuadCurve(to: CGPoint(x: s * 0.57, y: s * 0.30), control: CGPoint(x: s * 0.56, y: s * 0.24))
        context.stroke(trigger, with: .color(palette.stroke), style: StrokeStyle(lineWidth: 1.15 * u, lineCap: .round))

        let headRect = CGRect(x: s * 0.27, y: s * 0.10, width: s * 0.28, height: s * 0.135)
        let headPath = Path(roundedRect: headRect, cornerRadius: s * 0.048)
        context.fill(
            headPath,
            with: .linearGradient(
                Gradient(colors: [palette.highlight, palette.glassMid, palette.glassBottom]),
                startPoint: CGPoint(x: headRect.minX, y: headRect.minY),
                endPoint: CGPoint(x: headRect.maxX, y: headRect.maxY)
            )
        )
        context.stroke(headPath, with: .color(palette.stroke), lineWidth: lw * 0.96)

        // Sparkling fanned 3D crystal mist micro-droplets spraying out to the upper-right
        let mistDots: [(CGFloat, CGFloat, CGFloat, Double)] = [
            (0.64, 0.17, 0.042, 0.95),
            (0.75, 0.11, 0.038, 0.90),
            (0.76, 0.23, 0.035, 0.86),
            (0.86, 0.08, 0.030, 0.78),
            (0.87, 0.19, 0.032, 0.84),
            (0.85, 0.30, 0.028, 0.72),
        ]
        for (mx, my, mr, alpha) in mistDots {
            let r = s * mr
            let rect = CGRect(x: s * mx - r, y: s * my - r, width: r * 2, height: r * 2)
            let p = Path(ellipseIn: rect)
            context.fill(
                p,
                with: .radialGradient(
                    Gradient(colors: [palette.highlight, palette.waterLight, palette.waterDeep.opacity(alpha)]),
                    center: CGPoint(x: rect.minX + r * 0.65, y: rect.minY + r * 0.65),
                    startRadius: 0.1,
                    endRadius: r * 1.25
                )
            )
            context.stroke(p, with: .color(palette.stroke.opacity(alpha * 0.75)), lineWidth: 0.45 * u)
        }
    }

    // MARK: - 9. Palette Knife (45° angled faceted crystal-glass palette knife trowel with specular bevel)

    private nonisolated static func drawPaletteKnife(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.14 : 1.0) * u

        context.drawLayer { layer in
            layer.translateBy(x: s * 0.50, y: s * 0.50)
            layer.rotate(by: .degrees(44))

            // Elongated sculpted faceted diamond-trowel blade (upper-right)
            var blade = Path()
            blade.move(to: CGPoint(x: 0, y: -s * 0.49))
            blade.addCurve(
                to: CGPoint(x: s * 0.145, y: -s * 0.08),
                control1: CGPoint(x: s * 0.095, y: -s * 0.36),
                control2: CGPoint(x: s * 0.155, y: -s * 0.20)
            )
            blade.addQuadCurve(
                to: CGPoint(x: s * 0.038, y: s * 0.06),
                control: CGPoint(x: s * 0.12, y: s * 0.02)
            )
            blade.addLine(to: CGPoint(x: -s * 0.038, y: s * 0.06))
            blade.addQuadCurve(
                to: CGPoint(x: -s * 0.145, y: -s * 0.08),
                control: CGPoint(x: -s * 0.12, y: s * 0.02)
            )
            blade.addCurve(
                to: CGPoint(x: 0, y: -s * 0.49),
                control1: CGPoint(x: -s * 0.155, y: -s * 0.20),
                control2: CGPoint(x: -s * 0.095, y: -s * 0.36)
            )
            blade.closeSubpath()

            // Two-plane faceted crystal shading (bright sunlit ice left facet + luminous aqua right facet)
            layer.fill(
                blade,
                with: .linearGradient(
                    Gradient(colors: [
                        palette.highlight,
                        palette.glassTop,
                        palette.waterLight.opacity(0.85),
                        palette.waterDeep.opacity(0.65),
                    ]),
                    startPoint: CGPoint(x: -s * 0.15, y: -s * 0.22),
                    endPoint: CGPoint(x: s * 0.15, y: -s * 0.04)
                )
            )

            // Razor-sharp gleaming central facet bevel ridge
            var ridge = Path()
            ridge.move(to: CGPoint(x: -s * 0.008, y: -s * 0.43))
            ridge.addLine(to: CGPoint(x: -s * 0.008, y: s * 0.01))
            layer.stroke(
                ridge,
                with: .color(palette.highlight),
                style: StrokeStyle(lineWidth: 1.1 * u, lineCap: .round)
            )
            layer.stroke(blade, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))

            // Slim sculpted crystal gooseneck stem
            let neckRect = CGRect(x: -s * 0.034, y: s * 0.06, width: s * 0.068, height: s * 0.10)
            layer.fill(
                Path(neckRect),
                with: .linearGradient(
                    Gradient(colors: [palette.highlight, palette.metallicLight, palette.metallicDark]),
                    startPoint: CGPoint(x: neckRect.minX, y: neckRect.midY),
                    endPoint: CGPoint(x: neckRect.maxX, y: neckRect.midY)
                )
            )
            layer.stroke(Path(neckRect), with: .color(palette.stroke), lineWidth: lw * 0.92)

            // Ergonomic rounded crystal glass handle (lower-left)
            var handle = Path()
            handle.move(to: CGPoint(x: -s * 0.056, y: s * 0.16))
            handle.addLine(to: CGPoint(x: s * 0.056, y: s * 0.16))
            handle.addCurve(
                to: CGPoint(x: s * 0.078, y: s * 0.405),
                control1: CGPoint(x: s * 0.082, y: s * 0.25),
                control2: CGPoint(x: s * 0.088, y: s * 0.34)
            )
            handle.addArc(
                center: CGPoint(x: 0, y: s * 0.405),
                radius: s * 0.078,
                startAngle: .degrees(0),
                endAngle: .degrees(180),
                clockwise: false
            )
            handle.addCurve(
                to: CGPoint(x: -s * 0.056, y: s * 0.16),
                control1: CGPoint(x: -s * 0.088, y: s * 0.34),
                control2: CGPoint(x: -s * 0.082, y: s * 0.25)
            )
            handle.closeSubpath()

            layer.fill(
                handle,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop, palette.glassMid, palette.waterDeep.opacity(0.75)]),
                    startPoint: CGPoint(x: -s * 0.08, y: s * 0.20),
                    endPoint: CGPoint(x: s * 0.08, y: s * 0.45)
                )
            )
            var handleGlare = Path()
            handleGlare.move(to: CGPoint(x: -s * 0.028, y: s * 0.20))
            handleGlare.addLine(to: CGPoint(x: -s * 0.034, y: s * 0.39))
            layer.stroke(handleGlare, with: .color(palette.highlight), style: StrokeStyle(lineWidth: 0.95 * u, lineCap: .round))
            layer.stroke(handle, with: .color(palette.stroke), lineWidth: lw)
        }
    }

    // MARK: - 10. Dynamics Sliders (3 crisp horizontal glass rails with glossy 3D aqua crystal beads)

    private nonisolated static func drawDynamicsSliders(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.12 : 0.98) * u
        let rows: [(CGFloat, CGFloat)] = [
            (0.22, 0.67),
            (0.50, 0.34),
            (0.78, 0.65),
        ]
        let leftX = s * 0.11
        let rightX = s * 0.89
        let railH = 2.1 * u
        let knobR = s * 0.106

        for (ry, kxFrac) in rows {
            let y = s * ry
            let kx = s * kxFrac

            // Recessed translucent glass equalizer channel
            let railRect = CGRect(x: leftX, y: y - railH * 0.5, width: rightX - leftX, height: railH)
            let railPath = Path(roundedRect: railRect, cornerRadius: railH * 0.5)
            context.fill(railPath, with: .color(palette.glassMid.opacity(0.65)))
            context.stroke(railPath, with: .color(palette.secondaryStroke.opacity(0.72)), lineWidth: 0.62 * u)

            // Illuminated translucent cerulean liquid segment left of bead
            let fillRect = CGRect(x: leftX, y: y - railH * 0.5, width: max(kx - leftX, railH), height: railH)
            let fillPath = Path(roundedRect: fillRect, cornerRadius: railH * 0.5)
            context.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(colors: [palette.waterLight, palette.waterDeep]),
                    startPoint: CGPoint(x: leftX, y: y),
                    endPoint: CGPoint(x: kx, y: y)
                )
            )

            // Glossy 3D spherical aqua-crystal bead
            let knobRect = CGRect(x: kx - knobR, y: y - knobR, width: knobR * 2, height: knobR * 2)
            let knobPath = Path(ellipseIn: knobRect)
            context.fill(
                knobPath,
                with: .radialGradient(
                    Gradient(colors: [
                        palette.highlight,
                        palette.glassMid,
                        palette.waterLight,
                        palette.waterDeep.opacity(0.86),
                    ]),
                    center: CGPoint(x: kx - knobR * 0.30, y: y - knobR * 0.32),
                    startRadius: 0.2,
                    endRadius: knobR * 1.25
                )
            )
            // Pinpoint white specular catchlight on bead
            let glintR = max(knobR * 0.32, 0.75)
            let glintRect = CGRect(x: kx - knobR * 0.34 - glintR * 0.5, y: y - knobR * 0.36 - glintR * 0.5, width: glintR, height: glintR)
            context.fill(Path(ellipseIn: glintRect), with: .color(palette.highlight))
            context.stroke(knobPath, with: .color(palette.stroke), lineWidth: lw * 0.90)
        }
    }

    // MARK: - 11. Clear Bin (3D fluted translucent crystal glass waste bin with vertical ribs & lid gleam)

    private nonisolated static func drawClearBin(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.14 : 1.0) * u

        // Sculpted arched crystal lid handle
        var handle = Path()
        handle.move(to: CGPoint(x: s * 0.36, y: s * 0.24))
        handle.addLine(to: CGPoint(x: s * 0.36, y: s * 0.175))
        handle.addQuadCurve(to: CGPoint(x: s * 0.43, y: s * 0.12), control: CGPoint(x: s * 0.36, y: s * 0.12))
        handle.addLine(to: CGPoint(x: s * 0.57, y: s * 0.12))
        handle.addQuadCurve(to: CGPoint(x: s * 0.64, y: s * 0.175), control: CGPoint(x: s * 0.64, y: s * 0.12))
        handle.addLine(to: CGPoint(x: s * 0.64, y: s * 0.24))
        context.stroke(handle, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw * 1.05, lineCap: .round, lineJoin: .round))

        // Tapered translucent crystal canister body
        var body = Path()
        body.move(to: CGPoint(x: s * 0.22, y: s * 0.30))
        body.addLine(to: CGPoint(x: s * 0.78, y: s * 0.30))
        body.addLine(to: CGPoint(x: s * 0.72, y: s * 0.84))
        body.addQuadCurve(to: CGPoint(x: s * 0.64, y: s * 0.91), control: CGPoint(x: s * 0.71, y: s * 0.91))
        body.addLine(to: CGPoint(x: s * 0.36, y: s * 0.91))
        body.addQuadCurve(to: CGPoint(x: s * 0.28, y: s * 0.84), control: CGPoint(x: s * 0.29, y: s * 0.91))
        body.closeSubpath()

        context.fill(
            body,
            with: .linearGradient(
                Gradient(colors: [
                    palette.glassTop,
                    palette.glassMid,
                    palette.waterLight.opacity(0.75),
                    palette.glassBottom,
                ]),
                startPoint: CGPoint(x: s * 0.22, y: s * 0.30),
                endPoint: CGPoint(x: s * 0.78, y: s * 0.91)
            )
        )

        // Thick luminous crystal base band inside canister
        context.drawLayer { baseLayer in
            baseLayer.clip(to: body)
            let baseRect = CGRect(x: s * 0.24, y: s * 0.83, width: s * 0.52, height: s * 0.09)
            baseLayer.fill(
                Path(baseRect),
                with: .linearGradient(
                    Gradient(colors: [palette.highlight.opacity(0.84), palette.waterLight.opacity(0.56)]),
                    startPoint: CGPoint(x: s * 0.50, y: s * 0.83),
                    endPoint: CGPoint(x: s * 0.50, y: s * 0.91)
                )
            )
        }

        // 3 sculpted vertical 3D fluted crystal ribs (shadow flute + gleaming specular crystal ridge)
        let flutes: [(CGFloat, CGFloat)] = [
            (0.36, 0.39),
            (0.50, 0.50),
            (0.64, 0.61),
        ]
        for (topX, botX) in flutes {
            var rib = Path()
            rib.move(to: CGPoint(x: s * topX, y: s * 0.40))
            rib.addLine(to: CGPoint(x: s * botX, y: s * 0.79))
            context.stroke(
                rib,
                with: .color(palette.secondaryStroke.opacity(0.84)),
                style: StrokeStyle(lineWidth: 1.05 * u, lineCap: .round)
            )

            var glint = Path()
            glint.move(to: CGPoint(x: s * topX - 0.9 * u, y: s * 0.40))
            glint.addLine(to: CGPoint(x: s * botX - 0.9 * u, y: s * 0.78))
            context.stroke(
                glint,
                with: .color(palette.highlight.opacity(0.92)),
                style: StrokeStyle(lineWidth: 0.8 * u, lineCap: .round)
            )
        }

        context.stroke(body, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))

        // Crisp beveled crystal lid bar with bright top reflection
        let lidRect = CGRect(x: s * 0.15, y: s * 0.23, width: s * 0.70, height: s * 0.08)
        let lidPath = Path(roundedRect: lidRect, cornerRadius: s * 0.04)
        context.fill(
            lidPath,
            with: .linearGradient(
                Gradient(colors: [palette.highlight, palette.glassMid, palette.glassBottom]),
                startPoint: CGPoint(x: lidRect.midX, y: lidRect.minY),
                endPoint: CGPoint(x: lidRect.midX, y: lidRect.maxY)
            )
        )
        context.stroke(lidPath, with: .color(palette.stroke), lineWidth: lw)
    }

    // MARK: - 12. Water Tumbler (Lush 3D clear crystal glass cup half-filled with glowing aqua water)

    private nonisolated static func drawWaterTumbler(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.18 : 1.04) * u

        // Tapered crystal studio tumbler silhouette
        var glassBody = Path()
        glassBody.move(to: CGPoint(x: s * 0.15, y: s * 0.21))
        glassBody.addLine(to: CGPoint(x: s * 0.85, y: s * 0.21))
        glassBody.addLine(to: CGPoint(x: s * 0.76, y: s * 0.83))
        glassBody.addQuadCurve(
            to: CGPoint(x: s * 0.65, y: s * 0.91),
            control: CGPoint(x: s * 0.75, y: s * 0.91)
        )
        glassBody.addLine(to: CGPoint(x: s * 0.35, y: s * 0.91))
        glassBody.addQuadCurve(
            to: CGPoint(x: s * 0.24, y: s * 0.83),
            control: CGPoint(x: s * 0.25, y: s * 0.91)
        )
        glassBody.closeSubpath()

        // Translucent clear crystal glass walls
        context.fill(
            glassBody,
            with: .linearGradient(
                Gradient(colors: [
                    palette.glassTop.opacity(0.86),
                    palette.glassMid.opacity(0.52),
                    palette.glassTop.opacity(0.82),
                ]),
                startPoint: CGPoint(x: s * 0.15, y: s * 0.52),
                endPoint: CGPoint(x: s * 0.85, y: s * 0.52)
            )
        )

        // Glowing translucent cerulean-aqua water + curved 3D meniscus + thick crystal base
        context.drawLayer { waterLayer in
            waterLayer.clip(to: glassBody)

            var waterFill = Path()
            waterFill.move(to: CGPoint(x: s * 0.16, y: s * 0.49))
            waterFill.addCurve(
                to: CGPoint(x: s * 0.84, y: s * 0.48),
                control1: CGPoint(x: s * 0.37, y: s * 0.56),
                control2: CGPoint(x: s * 0.62, y: s * 0.42)
            )
            waterFill.addLine(to: CGPoint(x: s * 0.80, y: s * 0.83))
            waterFill.addLine(to: CGPoint(x: s * 0.20, y: s * 0.83))
            waterFill.closeSubpath()

            waterLayer.fill(
                waterFill,
                with: .linearGradient(
                    Gradient(colors: [palette.waterLight, palette.waterDeep]),
                    startPoint: CGPoint(x: s * 0.50, y: s * 0.45),
                    endPoint: CGPoint(x: s * 0.50, y: s * 0.84)
                )
            )

            // Luminous 3D elliptical liquid surface meniscus sheen
            let meniscusRect = CGRect(x: s * 0.19, y: s * 0.44, width: s * 0.62, height: s * 0.10)
            waterLayer.fill(
                Path(ellipseIn: meniscusRect),
                with: .linearGradient(
                    Gradient(colors: [palette.highlight.opacity(0.75), palette.waterLight.opacity(0.82)]),
                    startPoint: CGPoint(x: s * 0.50, y: meniscusRect.minY),
                    endPoint: CGPoint(x: s * 0.50, y: meniscusRect.maxY)
                )
            )

            // Bright curved front water-meniscus highlight
            var waveRim = Path()
            waveRim.move(to: CGPoint(x: s * 0.20, y: s * 0.49))
            waveRim.addCurve(
                to: CGPoint(x: s * 0.80, y: s * 0.48),
                control1: CGPoint(x: s * 0.38, y: s * 0.56),
                control2: CGPoint(x: s * 0.61, y: s * 0.42)
            )
            waterLayer.stroke(
                waveRim,
                with: .color(palette.highlight),
                style: StrokeStyle(lineWidth: 1.25 * u, lineCap: .round)
            )

            // Thick optical crystal base refraction slab
            let baseSlab = CGRect(x: s * 0.21, y: s * 0.81, width: s * 0.58, height: s * 0.11)
            waterLayer.fill(
                Path(baseSlab),
                with: .linearGradient(
                    Gradient(colors: [palette.highlight.opacity(0.92), palette.waterLight.opacity(0.55)]),
                    startPoint: CGPoint(x: s * 0.50, y: s * 0.81),
                    endPoint: CGPoint(x: s * 0.50, y: s * 0.91)
                )
            )
        }

        // Bold vertical specular glass reflections along left and right walls
        var leftGlare = Path()
        leftGlare.move(to: CGPoint(x: s * 0.245, y: s * 0.30))
        leftGlare.addLine(to: CGPoint(x: s * 0.295, y: s * 0.78))
        context.stroke(leftGlare, with: .color(palette.highlight), style: StrokeStyle(lineWidth: 1.45 * u, lineCap: .round))

        var rightGlare = Path()
        rightGlare.move(to: CGPoint(x: s * 0.755, y: s * 0.33))
        rightGlare.addLine(to: CGPoint(x: s * 0.715, y: s * 0.74))
        context.stroke(rightGlare, with: .color(palette.highlight.opacity(0.62)), style: StrokeStyle(lineWidth: 0.85 * u, lineCap: .round))

        // Crisp outer glass tumbler walls & rounded base
        var outerContour = Path()
        outerContour.move(to: CGPoint(x: s * 0.15, y: s * 0.21))
        outerContour.addLine(to: CGPoint(x: s * 0.24, y: s * 0.83))
        outerContour.addQuadCurve(to: CGPoint(x: s * 0.35, y: s * 0.91), control: CGPoint(x: s * 0.25, y: s * 0.91))
        outerContour.addLine(to: CGPoint(x: s * 0.65, y: s * 0.91))
        outerContour.addQuadCurve(to: CGPoint(x: s * 0.76, y: s * 0.83), control: CGPoint(x: s * 0.75, y: s * 0.91))
        outerContour.addLine(to: CGPoint(x: s * 0.85, y: s * 0.21))
        context.stroke(outerContour, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))

        // Luminous elliptical crystal rim at top
        let rimRect = CGRect(x: s * 0.15, y: s * 0.14, width: s * 0.70, height: s * 0.14)
        let rimPath = Path(ellipseIn: rimRect)
        context.fill(rimPath, with: .color(palette.glassTop.opacity(0.62)))
        context.stroke(rimPath, with: .color(palette.stroke), lineWidth: lw * 0.96)
    }

    // MARK: - 13. Wash Curve (Bold sculptural dimensional silver-aqua liquid S-curve brushstroke ribbon)

    private nonisolated static func drawWashCurve(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        // Bold, plump, variable-width sculpted liquid brushstroke S-ribbon
        var ribbon = Path()
        ribbon.move(to: CGPoint(x: s * 0.06, y: s * 0.64))
        // Upper undulating crest swelling richly over the left arch and right belly
        ribbon.addCurve(
            to: CGPoint(x: s * 0.50, y: s * 0.43),
            control1: CGPoint(x: s * 0.18, y: s * 0.21),
            control2: CGPoint(x: s * 0.38, y: s * 0.22)
        )
        ribbon.addCurve(
            to: CGPoint(x: s * 0.94, y: s * 0.37),
            control1: CGPoint(x: s * 0.64, y: s * 0.62),
            control2: CGPoint(x: s * 0.80, y: s * 0.59)
        )
        // Lower sculpted return sweeping with generous calligraphic liquid volume
        ribbon.addCurve(
            to: CGPoint(x: s * 0.46, y: s * 0.62),
            control1: CGPoint(x: s * 0.84, y: s * 0.76),
            control2: CGPoint(x: s * 0.61, y: s * 0.80)
        )
        ribbon.addCurve(
            to: CGPoint(x: s * 0.06, y: s * 0.64),
            control1: CGPoint(x: s * 0.34, y: s * 0.45),
            control2: CGPoint(x: s * 0.20, y: s * 0.46)
        )
        ribbon.closeSubpath()

        // Dimensional metallic silver-aqua / cerulean 3D body shading
        context.fill(
            ribbon,
            with: .linearGradient(
                Gradient(colors: isActive
                    ? [palette.waterLight, palette.waterDeep, palette.stroke]
                    : [palette.metallicLight, palette.metallicDark, palette.waterDeep.opacity(0.88)]
                ),
                startPoint: CGPoint(x: s * 0.20, y: s * 0.24),
                endPoint: CGPoint(x: s * 0.76, y: s * 0.78)
            )
        )

        // Luminous aqua internal depth glow along the right liquid valley
        context.fill(
            ribbon,
            with: .radialGradient(
                Gradient(colors: [palette.waterLight.opacity(isActive ? 0.78 : 0.46), .clear]),
                center: CGPoint(x: s * 0.66, y: s * 0.60),
                startRadius: 0.5,
                endRadius: s * 0.34
            )
        )

        // Glossy dimensional specular highlight ridge gliding cleanly along the upper spine
        var ridge = Path()
        ridge.move(to: CGPoint(x: s * 0.14, y: s * 0.53))
        ridge.addCurve(
            to: CGPoint(x: s * 0.49, y: s * 0.47),
            control1: CGPoint(x: s * 0.25, y: s * 0.30),
            control2: CGPoint(x: s * 0.39, y: s * 0.32)
        )
        ridge.addCurve(
            to: CGPoint(x: s * 0.86, y: s * 0.49),
            control1: CGPoint(x: s * 0.62, y: s * 0.62),
            control2: CGPoint(x: s * 0.75, y: s * 0.63)
        )
        context.stroke(
            ridge,
            with: .color(palette.highlight.opacity(0.94)),
            style: StrokeStyle(lineWidth: 1.45 * u, lineCap: .round)
        )

        context.stroke(
            ribbon,
            with: .color(palette.stroke.opacity(0.88)),
            style: StrokeStyle(lineWidth: 0.88 * u, lineCap: .round, lineJoin: .round)
        )
    }

    // MARK: - 14. Dry Hatch (Wide expressive dimensional painterly diagonal dry-brush scribble zig-zag)

    private nonisolated static func drawDryHatch(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        // Under-layer soft broad dry-brush wash texture for organic painterliness
        var underWash = Path()
        underWash.move(to: CGPoint(x: s * 0.10, y: s * 0.64))
        underWash.addLine(to: CGPoint(x: s * 0.31, y: s * 0.22))
        underWash.addLine(to: CGPoint(x: s * 0.32, y: s * 0.76))
        underWash.addLine(to: CGPoint(x: s * 0.57, y: s * 0.20))
        underWash.addLine(to: CGPoint(x: s * 0.54, y: s * 0.80))
        underWash.addLine(to: CGPoint(x: s * 0.81, y: s * 0.26))
        underWash.addLine(to: CGPoint(x: s * 0.88, y: s * 0.58))

        context.stroke(
            underWash,
            with: .linearGradient(
                Gradient(colors: isActive
                    ? [palette.waterLight.opacity(0.62), palette.waterDeep.opacity(0.54)]
                    : [palette.metallicLight.opacity(0.68), palette.metallicDark.opacity(0.42)]
                ),
                startPoint: CGPoint(x: s * 0.10, y: s * 0.22),
                endPoint: CGPoint(x: s * 0.88, y: s * 0.78)
            ),
            style: StrokeStyle(lineWidth: 3.4 * u, lineCap: .round, lineJoin: .round)
        )

        // Primary bold dimensional diagonal painterly zig-zag strokes
        var hatch = Path()
        hatch.move(to: CGPoint(x: s * 0.12, y: s * 0.62))
        hatch.addLine(to: CGPoint(x: s * 0.32, y: s * 0.23))
        hatch.addLine(to: CGPoint(x: s * 0.31, y: s * 0.76))
        hatch.addLine(to: CGPoint(x: s * 0.57, y: s * 0.21))
        hatch.addLine(to: CGPoint(x: s * 0.54, y: s * 0.79))
        hatch.addLine(to: CGPoint(x: s * 0.80, y: s * 0.27))
        hatch.addLine(to: CGPoint(x: s * 0.87, y: s * 0.56))

        context.stroke(
            hatch,
            with: .linearGradient(
                Gradient(colors: isActive
                    ? [palette.stroke, palette.waterDeep, palette.waterLight]
                    : [palette.metallicDark, palette.stroke, palette.metallicDark.opacity(0.85)]
                ),
                startPoint: CGPoint(x: s * 0.12, y: s * 0.76),
                endPoint: CGPoint(x: s * 0.87, y: s * 0.22)
            ),
            style: StrokeStyle(lineWidth: (isActive ? 2.45 : 2.25) * u, lineCap: .round, lineJoin: .round)
        )

        // Crisp dimensional specular sheen catching upper diagonal stroke ridges
        var topGlint = Path()
        topGlint.move(to: CGPoint(x: s * 0.17, y: s * 0.51))
        topGlint.addLine(to: CGPoint(x: s * 0.31, y: s * 0.25))
        topGlint.move(to: CGPoint(x: s * 0.41, y: s * 0.53))
        topGlint.addLine(to: CGPoint(x: s * 0.55, y: s * 0.24))
        topGlint.move(to: CGPoint(x: s * 0.64, y: s * 0.56))
        topGlint.addLine(to: CGPoint(x: s * 0.78, y: s * 0.30))
        context.stroke(
            topGlint,
            with: .color(palette.highlight.opacity(0.82)),
            style: StrokeStyle(lineWidth: 0.9 * u, lineCap: .round)
        )

        // Broken dry-bristle / graphite tooth feather strokes on outer edges
        var tooth = Path()
        tooth.move(to: CGPoint(x: s * 0.16, y: s * 0.77))
        tooth.addLine(to: CGPoint(x: s * 0.24, y: s * 0.64))
        tooth.move(to: CGPoint(x: s * 0.69, y: s * 0.75))
        tooth.addLine(to: CGPoint(x: s * 0.83, y: s * 0.53))
        tooth.move(to: CGPoint(x: s * 0.38, y: s * 0.74))
        tooth.addLine(to: CGPoint(x: s * 0.46, y: s * 0.61))
        context.stroke(
            tooth,
            with: .color(palette.secondaryStroke.opacity(0.78)),
            style: StrokeStyle(lineWidth: 1.15 * u, lineCap: .round)
        )
    }

    // MARK: - 15. Expressive Brush (45° sculpted crystal watercolor brush painting sweeping curved wet trail)

    private nonisolated static func drawExpressiveBrush(
        in context: inout GraphicsContext,
        s: CGFloat,
        u: CGFloat,
        palette: AquaIconPalette,
        isActive: Bool
    ) {
        let lw = (isActive ? 1.14 : 1.0) * u

        // Sweeping curved wet watercolor liquid trail trailing gracefully beneath the brush tip
        var trail = Path()
        trail.move(to: CGPoint(x: s * 0.05, y: s * 0.85))
        trail.addCurve(
            to: CGPoint(x: s * 0.50, y: s * 0.72),
            control1: CGPoint(x: s * 0.20, y: s * 0.74),
            control2: CGPoint(x: s * 0.36, y: s * 0.71)
        )
        trail.addCurve(
            to: CGPoint(x: s * 0.05, y: s * 0.85),
            control1: CGPoint(x: s * 0.41, y: s * 0.88),
            control2: CGPoint(x: s * 0.21, y: s * 0.90)
        )
        trail.closeSubpath()

        context.fill(
            trail,
            with: .linearGradient(
                Gradient(colors: [
                    palette.waterLight.opacity(0.24),
                    palette.waterLight.opacity(0.84),
                    palette.waterDeep.opacity(0.95),
                ]),
                startPoint: CGPoint(x: s * 0.05, y: s * 0.85),
                endPoint: CGPoint(x: s * 0.50, y: s * 0.74)
            )
        )

        // Wet specular shimmer riding along the liquid trail
        var trailGlint = Path()
        trailGlint.move(to: CGPoint(x: s * 0.18, y: s * 0.81))
        trailGlint.addQuadCurve(to: CGPoint(x: s * 0.41, y: s * 0.76), control: CGPoint(x: s * 0.30, y: s * 0.76))
        context.stroke(trailGlint, with: .color(palette.highlight.opacity(0.85)), style: StrokeStyle(lineWidth: 0.85 * u, lineCap: .round))

        context.drawLayer { layer in
            layer.translateBy(x: s * 0.58, y: s * 0.44)
            layer.rotate(by: .degrees(42))

            // Sculpted clear-glass crystal brush handle
            var handle = Path()
            handle.move(to: CGPoint(x: 0, y: -s * 0.48))
            handle.addCurve(
                to: CGPoint(x: s * 0.095, y: -s * 0.01),
                control1: CGPoint(x: s * 0.062, y: -s * 0.45),
                control2: CGPoint(x: s * 0.105, y: -s * 0.20)
            )
            handle.addLine(to: CGPoint(x: -s * 0.095, y: -s * 0.01))
            handle.addCurve(
                to: CGPoint(x: 0, y: -s * 0.48),
                control1: CGPoint(x: -s * 0.105, y: -s * 0.20),
                control2: CGPoint(x: -s * 0.062, y: -s * 0.45)
            )
            handle.closeSubpath()

            layer.fill(
                handle,
                with: .linearGradient(
                    Gradient(colors: [palette.glassTop, palette.glassMid, palette.glassBottom]),
                    startPoint: CGPoint(x: -s * 0.095, y: -s * 0.25),
                    endPoint: CGPoint(x: s * 0.095, y: -s * 0.10)
                )
            )
            var handleGlare = Path()
            handleGlare.move(to: CGPoint(x: -s * 0.028, y: -s * 0.38))
            handleGlare.addLine(to: CGPoint(x: -s * 0.046, y: -s * 0.07))
            layer.stroke(handleGlare, with: .color(palette.highlight), style: StrokeStyle(lineWidth: 1.0 * u, lineCap: .round))
            layer.stroke(handle, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))

            // Gleaming silver-ice ferrule collar
            let ferruleRect = CGRect(x: -s * 0.098, y: -s * 0.01, width: s * 0.196, height: s * 0.115)
            let ferrulePath = Path(roundedRect: ferruleRect, cornerRadius: s * 0.024)
            layer.fill(
                ferrulePath,
                with: .linearGradient(
                    Gradient(colors: [palette.highlight, palette.metallicLight, palette.glassMid, palette.metallicDark]),
                    startPoint: CGPoint(x: ferruleRect.minX, y: ferruleRect.midY),
                    endPoint: CGPoint(x: ferruleRect.maxX, y: ferruleRect.midY)
                )
            )
            layer.stroke(ferrulePath, with: .color(palette.stroke), lineWidth: lw * 0.96)

            // Plush loaded teardrop sable bristle head saturated with cerulean-slate watercolor
            var bristles = Path()
            bristles.move(to: CGPoint(x: -s * 0.092, y: s * 0.105))
            bristles.addLine(to: CGPoint(x: s * 0.092, y: s * 0.105))
            bristles.addCurve(
                to: CGPoint(x: -s * 0.025, y: s * 0.455),
                control1: CGPoint(x: s * 0.148, y: s * 0.26),
                control2: CGPoint(x: s * 0.068, y: s * 0.40)
            )
            bristles.addCurve(
                to: CGPoint(x: -s * 0.092, y: s * 0.105),
                control1: CGPoint(x: -s * 0.128, y: s * 0.35),
                control2: CGPoint(x: -s * 0.148, y: s * 0.22)
            )
            bristles.closeSubpath()

            layer.fill(
                bristles,
                with: .linearGradient(
                    Gradient(colors: [palette.glassMid, palette.waterLight, palette.waterDeep, palette.stroke]),
                    startPoint: CGPoint(x: -s * 0.04, y: s * 0.11),
                    endPoint: CGPoint(x: s * 0.04, y: s * 0.46)
                )
            )

            // Bold wet curved specular highlight arc on bristle belly
            var bristleGlint = Path()
            bristleGlint.move(to: CGPoint(x: -s * 0.052, y: s * 0.17))
            bristleGlint.addQuadCurve(
                to: CGPoint(x: -s * 0.036, y: s * 0.34),
                control: CGPoint(x: -s * 0.080, y: s * 0.26)
            )
            layer.stroke(bristleGlint, with: .color(palette.highlight), style: StrokeStyle(lineWidth: 1.0 * u, lineCap: .round))
            layer.stroke(bristles, with: .color(palette.stroke), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
        }
    }
}

// MARK: - 3D Sculpted Silver-Aqua Crystal / Mercury Brush-Size Sphere

/// Lush 3D silver-aqua crystal/mercury orb with crisp top-left specular crescent, deep refractive
/// lower caustics, and a soft luminous icy-aqua halo glow when `isActive == true` (zero harsh outer rings).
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
            // Soft luminous icy-aqua ambient crystal halo glow when active (no harsh cutting ring)
            if isActive {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: dark
                                ? [
                                    Color(.displayP3, red: 0.54, green: 0.88, blue: 1.0, opacity: 0.56),
                                    Color(.displayP3, red: 0.28, green: 0.72, blue: 0.98, opacity: 0.24),
                                    Color.clear,
                                ]
                                : [
                                    Color(.displayP3, red: 0.52, green: 0.86, blue: 0.99, opacity: 0.62),
                                    Color(.displayP3, red: 0.36, green: 0.76, blue: 0.98, opacity: 0.22),
                                    Color.clear,
                                ],
                            center: .center,
                            startRadius: diameter * 0.28,
                            endRadius: diameter * 0.88
                        )
                    )
                    .frame(width: diameter + 13, height: diameter + 13)
                    .blur(radius: 1.5)
            }

            // Sculpted 3D silver-aqua crystal/mercury sphere rendered via Canvas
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

                // 1. Spherical liquid-mercury / silver-aqua crystal body gradient
                let bodyColors: [Color] = if dark {
                    active
                        ? [
                            Color.white.opacity(0.96),
                            Color(.displayP3, red: 0.62, green: 0.89, blue: 1.0, opacity: 0.84),
                            Color(.displayP3, red: 0.22, green: 0.56, blue: 0.84, opacity: 0.86),
                            Color(.displayP3, red: 0.12, green: 0.32, blue: 0.54, opacity: 0.92),
                        ]
                        : [
                            Color.white.opacity(0.90),
                            Color(.displayP3, red: 0.70, green: 0.78, blue: 0.86, opacity: 0.72),
                            Color(.displayP3, red: 0.32, green: 0.40, blue: 0.50, opacity: 0.82),
                            Color(.displayP3, red: 0.18, green: 0.24, blue: 0.33, opacity: 0.90),
                        ]
                } else {
                    active
                        ? [
                            Color.white.opacity(0.99),
                            Color(.displayP3, red: 0.70, green: 0.91, blue: 1.0, opacity: 0.88),
                            Color(.displayP3, red: 0.26, green: 0.62, blue: 0.88, opacity: 0.82),
                            Color(.displayP3, red: 0.18, green: 0.44, blue: 0.68, opacity: 0.88),
                        ]
                        : [
                            Color.white.opacity(0.99),
                            Color(.displayP3, red: 0.82, green: 0.87, blue: 0.92, opacity: 0.86),
                            Color(.displayP3, red: 0.46, green: 0.55, blue: 0.65, opacity: 0.84),
                            Color(.displayP3, red: 0.28, green: 0.36, blue: 0.46, opacity: 0.90),
                        ]
                }

                context.fill(
                    sphere,
                    with: .radialGradient(
                        Gradient(colors: bodyColors),
                        center: CGPoint(x: rect.minX + d * 0.33, y: rect.minY + d * 0.27),
                        startRadius: d * 0.03,
                        endRadius: d * 0.74
                    )
                )

                // 2. Deep luminous lower-right internal caustic reflection pool
                context.fill(
                    sphere,
                    with: .radialGradient(
                        Gradient(colors: [
                            (active
                                ? Color(.displayP3, red: 0.74, green: 0.94, blue: 1.0, opacity: 1.0)
                                : Color(.displayP3, red: 0.88, green: 0.95, blue: 1.0, opacity: 1.0)
                            ).opacity(dark ? (active ? 0.82 : 0.54) : (active ? 0.86 : 0.68)),
                            .clear,
                        ]),
                        center: CGPoint(x: rect.minX + d * 0.66, y: rect.minY + d * 0.76),
                        startRadius: d * 0.02,
                        endRadius: d * 0.40
                    )
                )

                // 3. Lower-right curved internal caustic bounce arc hugging the bottom interior
                var lowerArc = Path()
                lowerArc.move(to: CGPoint(x: rect.minX + d * 0.44, y: rect.minY + d * 0.88))
                lowerArc.addQuadCurve(
                    to: CGPoint(x: rect.minX + d * 0.86, y: rect.minY + d * 0.54),
                    control: CGPoint(x: rect.minX + d * 0.80, y: rect.minY + d * 0.84)
                )
                context.stroke(
                    lowerArc,
                    with: .color(Color.white.opacity(dark ? (active ? 0.72 : 0.44) : (active ? 0.88 : 0.68))),
                    style: StrokeStyle(lineWidth: max(d * 0.07, 0.85), lineCap: .round)
                )

                // 4. Crisp bright top-left curved specular crescent highlight
                context.drawLayer { specLayer in
                    specLayer.translateBy(x: rect.minX + d * 0.32, y: rect.minY + d * 0.27)
                    specLayer.rotate(by: .degrees(-36))
                    let crescentRect = CGRect(x: -d * 0.19, y: -d * 0.10, width: d * 0.38, height: d * 0.20)
                    specLayer.fill(
                        Path(ellipseIn: crescentRect),
                        with: .color(Color.white.opacity(dark ? 0.94 : 1.0))
                    )
                }

                // 5. Razor-sharp secondary crystal pinpoint glint
                let pinR = max(d * 0.06, 0.75)
                let pinRect = CGRect(
                    x: rect.minX + d * 0.23 - pinR,
                    y: rect.minY + d * 0.47 - pinR,
                    width: pinR * 2,
                    height: pinR * 2
                )
                context.fill(Path(ellipseIn: pinRect), with: .color(Color.white.opacity(dark ? 0.78 : 0.94)))

                // 6. Refined pearl-silver / icy-aqua Fresnel perimeter edge
                let rimInset: CGFloat = 0.45
                let rimPath = Path(ellipseIn: rect.insetBy(dx: rimInset, dy: rimInset))
                context.stroke(
                    rimPath,
                    with: .linearGradient(
                        Gradient(colors: dark
                            ? [
                                Color.white.opacity(highContrast ? 0.88 : 0.74),
                                Color.white.opacity(0.24),
                                Color(.displayP3, red: 0.62, green: 0.90, blue: 1.0, opacity: active ? 0.82 : 0.42),
                            ]
                            : [
                                Color.white.opacity(0.98),
                                Color(.displayP3, red: 0.34, green: 0.48, blue: 0.62, opacity: highContrast ? 0.58 : 0.40),
                                Color.white.opacity(0.84),
                            ]
                        ),
                        startPoint: CGPoint(x: rect.minX, y: rect.minY),
                        endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                    ),
                    lineWidth: highContrast ? 1.05 : 0.85
                )
            }
            .frame(width: diameter, height: diameter)
            .shadow(
                color: active
                    ? Color(.displayP3, red: 0.28, green: 0.72, blue: 0.98, opacity: dark ? 0.55 : 0.42)
                    : Color.black.opacity(dark ? 0.46 : 0.22),
                radius: active ? max(diameter * 0.32, 4.5) : max(diameter * 0.20, 2.2),
                y: max(diameter * 0.10, 1.1)
            )
        }
        .frame(width: diameter, height: diameter)
        .scaleEffect(isActive && !reduceMotion ? 1.06 : 1.0)
        .animation(reduceMotion ? .easeOut(duration: 0.10) : LiquidGlassMotion.lensSpring, value: isActive)
        .allowsHitTesting(false)
    }
}
