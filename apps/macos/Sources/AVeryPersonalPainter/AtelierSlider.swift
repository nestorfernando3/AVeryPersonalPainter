import AVeryPersonalPainterCore
import AppKit
import SwiftUI

// MARK: - Atelier Material & Palette Tokens

enum AtelierPalette {
    static let ceruleanWet = Color(.displayP3, red: 0.16, green: 0.58, blue: 0.89, opacity: 1.0)
    static let ceruleanLight = Color(.displayP3, red: 0.52, green: 0.82, blue: 0.98, opacity: 1.0)
    static let amberUnsaved = Color(.displayP3, red: 0.86, green: 0.54, blue: 0.16, opacity: 1.0)
    static let warmTerracotta = Color(.displayP3, red: 0.72, green: 0.34, blue: 0.22, opacity: 1.0)
    static let porcelainLight = Color(.displayP3, red: 0.985, green: 0.980, blue: 0.968, opacity: 1.0)
    static let cottonPaperFrame = Color(.displayP3, red: 0.962, green: 0.954, blue: 0.934, opacity: 1.0)

    static func glassTint(for scheme: ColorScheme) -> Color {
        LiquidGlassTokens.fallbackSurfaceWash(for: scheme, reduceTransparency: false)
    }

    static func topEdgeSpecular(for scheme: ColorScheme) -> LinearGradient {
        LiquidGlassTokens.bezelRim(for: scheme)
    }

    static func recessedTrack(for scheme: ColorScheme) -> Color {
        LiquidGlassTokens.recessedTrough(for: scheme)
    }
}

// MARK: - Cotton Paper Macro Texture Loader (Bundle.main + Dev Fallback)

@MainActor
final class PaperTextureCache {
    static let shared = PaperTextureCache()
    private var images: [SupportKindChoice: NSImage] = [:]
    private var attempted: Set<SupportKindChoice> = []

    private init() {}

    func image(for kind: SupportKindChoice) -> NSImage? {
        if let cached = images[kind] {
            return cached
        }
        guard !attempted.contains(kind) else { return nil }
        attempted.insert(kind)

        let filename = kind.paperTextureFilename

        // 1. Packaged .app bundle: Contents/Resources/PaperTextures/<name>.png
        if let url = Bundle.main.url(forResource: filename, withExtension: "png", subdirectory: "PaperTextures"),
           let img = NSImage(contentsOf: url) {
            images[kind] = img
            return img
        }

        // 2. Flat bundle resource fallback
        if let url = Bundle.main.url(forResource: filename, withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            images[kind] = img
            return img
        }

        // 3. Development `swift run` fallback relative to package root
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AVeryPersonalPainter
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // macos
            .appendingPathComponent("Resources/PaperTextures/\(filename).png")
        if FileManager.default.fileExists(atPath: sourceURL.path),
           let img = NSImage(contentsOf: sourceURL) {
            images[kind] = img
            return img
        }

        return nil
    }
}

/// Color-faithful Display P3 cotton paper macro swatch — NEVER tinted or refracted by Liquid Glass.
struct CottonPaperSwatchView: View {
    let kind: SupportKindChoice
    var warmth: Float? = nil
    var cornerRadius: CGFloat = 7

    var body: some View {
        let resolvedWarmth = warmth ?? kind.defaultWarmth
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        kind.swatchTint
            .overlay {
                if let nsImage = PaperTextureCache.shared.image(for: kind) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                }
            }
            .overlay {
                // Subtle warmth tint glaze so live warmth adjustments reflect tactually
                if resolvedWarmth > 0.35 {
                    Color(.displayP3, red: 0.94, green: 0.80, blue: 0.56, opacity: Double((resolvedWarmth - 0.35) * 0.24))
                } else if resolvedWarmth < 0.25 {
                    Color(.displayP3, red: 0.90, green: 0.95, blue: 1.0, opacity: Double((0.25 - resolvedWarmth) * 0.22))
                }
            }
            .clipped()
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(Color.black.opacity(0.12), lineWidth: 0.7)
            )
    }
}

// MARK: - Bespoke Refractive Liquid Glass Atelier Sliders & Water Droplet Knob

enum AtelierSliderStyle {
    case ink
    case water
    case pigment(Color)
    case warmth
}

/// Thumb silhouette for `AtelierSlider`.
/// - `.waterDroplet`: Signature AQUA • Atelier crystal teardrop water bead pointing cleanly upward.
/// - `.capsuleLens`: Horizontal magnifying crystal capsule lens.
enum AtelierSliderThumbStyle: Sendable {
    case waterDroplet
    case capsuleLens
}

/// Authentic sculpted teardrop water droplet pointing cleanly upward, with true concentric `inset(by:)` support.
struct WaterDropletShape: InsettableShape {
    private let insetAmount: CGFloat

    init() {
        self.insetAmount = 0
    }

    private init(insetAmount: CGFloat) {
        self.insetAmount = insetAmount
    }

    func inset(by amount: CGFloat) -> WaterDropletShape {
        WaterDropletShape(insetAmount: insetAmount + amount)
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard r.width > 0.5, r.height > 0.5 else {
            return Path()
        }

        let w = r.width
        let h = r.height
        let midX = r.midX
        let waistY = r.minY + h * 0.63

        var path = Path()
        // Crisp sculpted teardrop apex pointing straight up
        path.move(to: CGPoint(x: midX, y: r.minY))

        // Right upper shoulder curving gracefully from apex down to circular belly waist
        path.addCurve(
            to: CGPoint(x: r.maxX, y: waistY),
            control1: CGPoint(x: midX + w * 0.08, y: r.minY + h * 0.14),
            control2: CGPoint(x: r.maxX, y: r.minY + h * 0.38)
        )

        // Right lower circular belly down to bottom pole
        path.addCurve(
            to: CGPoint(x: midX, y: r.maxY),
            control1: CGPoint(x: r.maxX, y: r.minY + h * 0.835),
            control2: CGPoint(x: midX + w * 0.28, y: r.maxY)
        )

        // Left lower circular belly up to left waist
        path.addCurve(
            to: CGPoint(x: r.minX, y: waistY),
            control1: CGPoint(x: midX - w * 0.28, y: r.maxY),
            control2: CGPoint(x: r.minX, y: r.minY + h * 0.835)
        )

        // Left upper shoulder tapering smoothly back into apex
        path.addCurve(
            to: CGPoint(x: midX, y: r.minY),
            control1: CGPoint(x: r.minX, y: r.minY + h * 0.38),
            control2: CGPoint(x: midX - w * 0.08, y: r.minY + h * 0.14)
        )

        path.closeSubpath()
        return path
    }
}

/// Shared crystal water-droplet thumb view used by both `AtelierSlider` and `AtelierRampSlider`.
private struct WaterDropletThumbView: View {
    let width: CGFloat
    let height: CGFloat
    let isDragging: Bool
    let causticColor: Color
    let tintColor: Color?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let shape = WaterDropletShape()
        let highContrast = colorSchemeContrast == .increased

        let bodyContent = ZStack {
            // Subtle optical refraction sheen inside the clear glass droplet
            shape
                .fill(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.white.opacity(isDragging ? 0.28 : 0.34),
                                Color.white.opacity(0.08),
                                causticColor.opacity(isDragging ? 0.42 : 0.30),
                            ]
                            : [
                                Color.white.opacity(isDragging ? 0.62 : 0.78),
                                Color.white.opacity(0.18),
                                causticColor.opacity(isDragging ? 0.36 : 0.26),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            // Soft aquatic cyan lower belly caustic glow
            shape
                .fill(
                    RadialGradient(
                        colors: [
                            causticColor.opacity(colorScheme == .dark ? (isDragging ? 0.62 : 0.46) : (isDragging ? 0.48 : 0.36)),
                            causticColor.opacity(0.08),
                            Color.clear,
                        ],
                        center: UnitPoint(x: 0.52, y: 0.78),
                        startRadius: 0.5,
                        endRadius: width * 0.62
                    )
                )

            // Crisp white specular top-left droplet reflection dot + micro pinpoint
            Ellipse()
                .fill(Color.white.opacity(colorScheme == .dark ? 0.88 : 0.98))
                .frame(width: width * 0.23, height: height * 0.24)
                .rotationEffect(.degrees(22))
                .offset(x: -width * 0.16, y: height * 0.02)

            Circle()
                .fill(Color.white.opacity(colorScheme == .dark ? 0.72 : 0.92))
                .frame(width: max(width * 0.11, 1.5), height: max(width * 0.11, 1.5))
                .offset(x: -width * 0.22, y: height * 0.22)
        }
        .frame(width: width, height: height)

        let rimGradient = LinearGradient(
            colors: colorScheme == .dark
                ? [
                    Color.white.opacity(highContrast ? 0.86 : (isDragging ? 0.78 : 0.62)),
                    causticColor.opacity(0.55),
                    Color.white.opacity(0.32),
                ]
                : [
                    Color.white.opacity(0.98),
                    Color(.displayP3, red: 0.26, green: 0.50, blue: 0.70, opacity: highContrast ? 0.62 : 0.40),
                    Color(.displayP3, red: 0.14, green: 0.34, blue: 0.52, opacity: highContrast ? 0.68 : 0.46),
                ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        if #available(macOS 26.0, *) {
            let base: Glass = .clear
            let tinted: Glass = tintColor.map { base.tint($0) } ?? base
            let resolved: Glass = tinted.interactive()

            bodyContent
                .glassEffect(resolved, in: shape)
                .overlay(
                    shape
                        .strokeBorder(rimGradient, lineWidth: isDragging ? 1.05 : 0.9)
                        .allowsHitTesting(false)
                )
                .shadow(
                    color: (isDragging ? causticColor : Color.black)
                        .opacity(colorScheme == .dark ? (isDragging ? 0.48 : 0.36) : (isDragging ? 0.30 : 0.18)),
                    radius: isDragging ? 5.5 : 3.2,
                    y: isDragging ? 2.4 : 1.5
                )
        } else {
            bodyContent
                .background(
                    ZStack {
                        if reduceTransparency {
                            shape.fill(
                                colorScheme == .dark
                                    ? Color(.displayP3, red: 0.24, green: 0.27, blue: 0.31, opacity: 0.94)
                                    : Color(.displayP3, red: 0.96, green: 0.98, blue: 1.0, opacity: 0.95)
                            )
                        } else {
                            shape.fill(.ultraThinMaterial)
                        }
                    }
                )
                .overlay(
                    shape
                        .strokeBorder(rimGradient, lineWidth: isDragging ? 1.05 : 0.9)
                        .allowsHitTesting(false)
                )
                .shadow(
                    color: (isDragging ? causticColor : Color.black)
                        .opacity(colorScheme == .dark ? 0.42 : 0.20),
                    radius: isDragging ? 5.0 : 3.0,
                    y: isDragging ? 2.2 : 1.4
                )
        }
    }
}

/// Tactile AQUA • Atelier Liquid Glass artist slider:
/// sleek translucent 6pt glass channel, radiant semantic Display P3 fluid fill with meniscus sheen,
/// and a crystal water-droplet bead (default) or magnifying capsule lens thumb with 1:1 continuous
/// tracking (zero grab jump) and deterministic `onEditingChanged` notifications.
struct AtelierSlider: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var style: AtelierSliderStyle = .ink
    var isDisabled: Bool = false
    var thumbStyle: AtelierSliderThumbStyle = .waterDroplet
    var onEditingChanged: ((Bool) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @GestureState private var isDragging: Bool = false

    private var normalizedFraction: Double {
        let span = max(range.upperBound - range.lowerBound, 1e-6)
        return min(max((value - range.lowerBound) / span, 0.0), 1.0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isDisabled ? .tertiary : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                Spacer(minLength: 6)
                Text(valueText)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(isDisabled ? .tertiary : .secondary)
            }

            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                let restThumbWidth: CGFloat = thumbStyle == .waterDroplet ? 14.0 : 22.0
                let activeThumbWidth: CGFloat = reduceMotion
                    ? restThumbWidth
                    : (thumbStyle == .waterDroplet ? 17.0 : 31.0)
                let thumbWidth: CGFloat = isDragging ? activeThumbWidth : restThumbWidth
                let thumbHeight: CGFloat = switch thumbStyle {
                case .waterDroplet:
                    (isDragging && !reduceMotion) ? 21.0 : 18.0
                case .capsuleLens:
                    (isDragging && !reduceMotion) ? 17.5 : 14.0
                }

                // Anchor travel range to `restThumbWidth` so value never jumps on pointer-down,
                // while visually clamping the swollen crystal thumb cleanly inside bounds.
                let travel = max(width - restThumbWidth, 1)
                let rawCenterX = restThumbWidth * 0.5 + CGFloat(normalizedFraction) * travel
                let visualCenterX = min(max(rawCenterX, thumbWidth * 0.5), width - thumbWidth * 0.5)
                let fillWidth = normalizedFraction <= 0.001 ? 0 : max(rawCenterX, 6)
                let trackHeight: CGFloat = 6.0

                ZStack(alignment: .leading) {
                    // Sleek recessed translucent liquid channel
                    Capsule(style: .continuous)
                        .fill(LiquidGlassTokens.recessedTrough(for: colorScheme, reduceTransparency: reduceTransparency))
                        .frame(height: trackHeight)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(LiquidGlassTokens.recessedStroke(for: colorScheme), lineWidth: 0.72)
                        )

                    // Radiant semantic fluid fill with glossy top meniscus sheen
                    if fillWidth > 0 {
                        Capsule(style: .continuous)
                            .fill(fillGradient)
                            .frame(width: min(fillWidth, width), height: trackHeight)
                            .overlay(
                                Capsule(style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.48), Color.clear],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .frame(width: min(fillWidth, width), height: trackHeight * 0.52),
                                alignment: .top
                            )
                            .shadow(
                                color: glowAccentColor.opacity(isDragging ? 0.36 : 0.14),
                                radius: isDragging ? 5.5 : 2.0,
                                y: 0
                            )
                    }

                    // Refractive crystal thumb (water droplet bead or magnifying capsule lens)
                    Group {
                        switch thumbStyle {
                        case .waterDroplet:
                            WaterDropletThumbView(
                                width: thumbWidth,
                                height: thumbHeight,
                                isDragging: isDragging,
                                causticColor: dropletCausticColor,
                                tintColor: isDragging ? thumbTintColor : nil
                            )
                        case .capsuleLens:
                            sliderGlassLensThumb(width: thumbWidth, height: thumbHeight)
                        }
                    }
                    .position(x: visualCenterX, y: proxy.size.height * 0.5)
                    .animation(
                        reduceMotion ? .easeOut(duration: 0.10) : LiquidGlassMotion.sliderSwell,
                        value: isDragging
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isDragging) { _, state, _ in
                            if !isDisabled {
                                state = true
                            }
                        }
                        .onChanged { drag in
                            guard !isDisabled else { return }
                            let rawFraction = (drag.location.x - restThumbWidth * 0.5) / travel
                            let clamped = min(max(Double(rawFraction), 0.0), 1.0)
                            value = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
                        }
                        .onEnded { drag in
                            guard !isDisabled else { return }
                            let rawFraction = (drag.location.x - restThumbWidth * 0.5) / travel
                            let clamped = min(max(Double(rawFraction), 0.0), 1.0)
                            value = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
                        }
                )
            }
            .frame(height: thumbStyle == .waterDroplet ? 22 : 19)
            .onChange(of: isDragging) { _, editing in
                onEditingChanged?(editing)
            }
        }
        .opacity(isDisabled ? 0.42 : 1.0)
        .allowsHitTesting(!isDisabled)
    }

    @ViewBuilder
    private func sliderGlassLensThumb(width: CGFloat, height: CGFloat) -> some View {
        let shape = Capsule(style: .continuous)
        ZStack {
            shape
                .fill(
                    RadialGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.white.opacity(isDragging ? 0.16 : 0.28),
                                Color.white.opacity(isDragging ? 0.04 : 0.10),
                            ]
                            : [
                                Color.white.opacity(isDragging ? 0.34 : 0.72),
                                Color.white.opacity(isDragging ? 0.08 : 0.34),
                            ],
                        center: UnitPoint(x: 0.35, y: 0.25),
                        startRadius: 1,
                        endRadius: width * 0.65
                    )
                )

            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.42 : 0.86),
                            Color.clear,
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .padding(.horizontal, 2.5)
                .padding(.top, 1.5)
                .padding(.bottom, height * 0.50)
        }
        .frame(width: width, height: height)
        .liquidGlassLens(
            in: shape,
            tint: isDragging ? thumbTintColor : nil,
            interactive: true,
            isProminent: isDragging
        )
    }

    private var fillGradient: LinearGradient {
        switch style {
        case .ink:
            if colorScheme == .dark {
                return LinearGradient(
                    colors: [
                        Color(.displayP3, red: 0.56, green: 0.55, blue: 0.53, opacity: 0.78),
                        Color(.displayP3, red: 0.86, green: 0.84, blue: 0.80, opacity: 0.96),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            } else {
                return LinearGradient(
                    colors: [
                        Color(.displayP3, red: 0.36, green: 0.35, blue: 0.33, opacity: 0.65),
                        Color(.displayP3, red: 0.18, green: 0.18, blue: 0.17, opacity: 0.90),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }

        case .water:
            return LinearGradient(
                colors: [
                    LiquidGlassTokens.aquaCeruleanLight,
                    LiquidGlassTokens.aquaCeruleanDeep,
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

        case .pigment(let swatch):
            return LinearGradient(
                colors: [
                    swatch.opacity(0.45),
                    swatch.opacity(0.96),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

        case .warmth:
            return LinearGradient(
                colors: [
                    Color(.displayP3, red: 0.88, green: 0.92, blue: 0.97, opacity: 0.94),
                    Color(.displayP3, red: 0.93, green: 0.77, blue: 0.52, opacity: 0.96),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }

    private var dropletCausticColor: Color {
        switch style {
        case .water:
            return LiquidGlassTokens.aquaCeruleanLight
        case .pigment(let swatch):
            return swatch
        case .warmth:
            return AtelierPalette.amberUnsaved
        case .ink:
            return LiquidGlassTokens.aquaCeruleanLight.opacity(0.75)
        }
    }

    private var thumbTintColor: Color? {
        switch style {
        case .water:
            return LiquidGlassTokens.aquaCeruleanDeep.opacity(0.28)
        case .pigment(let swatch):
            return swatch.opacity(0.26)
        case .ink, .warmth:
            return nil
        }
    }

    private var glowAccentColor: Color {
        switch style {
        case .water:
            return LiquidGlassTokens.aquaCeruleanDeep
        case .pigment(let swatch):
            return swatch
        case .warmth:
            return AtelierPalette.amberUnsaved
        case .ink:
            return colorScheme == .dark ? .white : .black
        }
    }
}

// MARK: - Rising Triangular Wedge Ramp Slider (Canvas Gravity / Tilt)

/// Translucent rising right-triangle wedge sloping upward left-to-right with crisp rounded base vertices.
private struct RampWedgeShape: Shape {
    func path(in rect: CGRect) -> Path {
        guard rect.width > 2, rect.height > 2 else { return Path() }

        let corner: CGFloat = min(2.0, rect.height * 0.14)
        let bl = CGPoint(x: rect.minX, y: rect.maxY)
        let br = CGPoint(x: rect.maxX, y: rect.maxY)
        let tr = CGPoint(x: rect.maxX, y: rect.minY)

        // Unit vector along the rising hypotenuse from bottom-left to top-right
        let dx = tr.x - bl.x
        let dy = tr.y - bl.y
        let len = max(hypot(dx, dy), 1)
        let ux = dx / len
        let uy = dy / len

        var path = Path()
        // Start slightly up the rising slope from bottom-left
        path.move(to: CGPoint(x: bl.x + ux * corner, y: bl.y + uy * corner))
        // Hypotenuse up toward top-right vertex
        path.addLine(to: CGPoint(x: tr.x - ux * corner, y: tr.y - uy * corner))
        path.addQuadCurve(to: CGPoint(x: tr.x, y: tr.y + corner), control: tr)
        // Right vertical edge down to bottom-right vertex
        path.addLine(to: CGPoint(x: br.x, y: br.y - corner))
        path.addQuadCurve(to: CGPoint(x: br.x - corner, y: br.y), control: br)
        // Flat base back to bottom-left vertex
        path.addLine(to: CGPoint(x: bl.x + corner, y: bl.y))
        path.addQuadCurve(to: CGPoint(x: bl.x + ux * corner, y: bl.y + uy * corner), control: bl)
        path.closeSubpath()
        return path
    }
}

/// Graduated rising triangular Liquid Glass ramp slider (e.g. *Canvas Gravity / Tilt*):
/// translucent right-triangle wedge (`16pt` tall) with progressive luminous cerulean water fill,
/// crisp Fresnel glass outline, hairline crystal indicator, and a petite water droplet riding the slope.
struct AtelierRampSlider: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var isDisabled: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @GestureState private var isDragging: Bool = false

    private var normalizedFraction: Double {
        let span = max(range.upperBound - range.lowerBound, 1e-6)
        return min(max((value - range.lowerBound) / span, 0.0), 1.0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isDisabled ? .tertiary : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                Spacer(minLength: 6)
                Text(valueText)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(isDisabled ? .tertiary : .secondary)
            }

            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                let controlHeight = proxy.size.height
                let rampHeight: CGFloat = 16.0
                let rampBottomY = controlHeight - 2.0
                let rampTopY = rampBottomY - rampHeight

                let restDropletW: CGFloat = 11.0
                let activeDropletW: CGFloat = reduceMotion ? 11.0 : 13.5
                let dropletW: CGFloat = isDragging ? activeDropletW : restDropletW
                let dropletH: CGFloat = (isDragging && !reduceMotion) ? 16.5 : 14.0

                let travel = max(width - restDropletW, 1)
                let rawX = restDropletW * 0.5 + CGFloat(normalizedFraction) * travel
                let visualX = min(max(rawX, dropletW * 0.5), width - dropletW * 0.5)
                let fillExtentX = normalizedFraction <= 0.001 ? 0 : (normalizedFraction >= 0.999 ? width : rawX)

                // Exact height of the hypotenuse directly at `rawX`
                let slopeProgress = min(max(rawX / width, 0), 1)
                let slopeYAtIndicator = rampBottomY - slopeProgress * rampHeight
                let dropletCenterY = min(
                    max(slopeYAtIndicator - 1.5, dropletH * 0.5),
                    controlHeight - dropletH * 0.5
                )

                ZStack(alignment: .topLeading) {
                    // Translucent recessed glass triangle wedge
                    ZStack(alignment: .leading) {
                        RampWedgeShape()
                            .fill(LiquidGlassTokens.recessedTrough(for: colorScheme, reduceTransparency: reduceTransparency))

                        // Subtle glass frost reflection along the inside of the triangle
                        RampWedgeShape()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(colorScheme == .dark ? 0.12 : 0.42),
                                        Color.clear,
                                    ],
                                    startPoint: .topTrailing,
                                    endPoint: .bottomLeading
                                )
                            )

                        // Progressive luminous cerulean aquatic fill clipped cleanly to the full wedge silhouette
                        if fillExtentX > 0 {
                            Color.clear
                                .overlay(alignment: .leading) {
                                    Rectangle()
                                        .fill(
                                            LinearGradient(
                                                colors: [
                                                    LiquidGlassTokens.aquaCeruleanLight.opacity(0.88),
                                                    LiquidGlassTokens.aquaCeruleanDeep.opacity(0.96),
                                                ],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                        )
                                        .overlay(
                                            LinearGradient(
                                                colors: [Color.white.opacity(0.42), Color.clear],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            )
                                        )
                                        .frame(width: min(fillExtentX, width), height: rampHeight)
                                }
                                .frame(width: width, height: rampHeight)
                                .clipShape(RampWedgeShape())
                        }

                        // Crisp hairline crystal vertical indicator inside the wedge
                        if normalizedFraction > 0.01 {
                            let barHeight = max(rampBottomY - slopeYAtIndicator, 1.5)
                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(colorScheme == .dark ? 0.90 : 0.98),
                                            LiquidGlassTokens.aquaCeruleanLight.opacity(0.65),
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(width: 1.0, height: barHeight)
                                .position(x: rawX, y: rampHeight - barHeight * 0.5)
                        }

                        // Thin Fresnel glass outline tracing the triangular ramp
                        RampWedgeShape()
                            .stroke(
                                LinearGradient(
                                    colors: colorScheme == .dark
                                        ? [
                                            Color.white.opacity(colorSchemeContrast == .increased ? 0.52 : 0.34),
                                            Color.white.opacity(0.16),
                                        ]
                                        : [
                                            Color(.displayP3, red: 0.25, green: 0.45, blue: 0.62, opacity: colorSchemeContrast == .increased ? 0.50 : 0.32),
                                            Color.white.opacity(0.82),
                                        ],
                                    startPoint: .topTrailing,
                                    endPoint: .bottomLeading
                                ),
                                lineWidth: colorSchemeContrast == .increased ? 1.05 : 0.85
                            )
                    }
                    .frame(width: width, height: rampHeight)
                    .offset(y: rampTopY)

                    // Petite crystal water droplet riding smoothly up and down the rising slope
                    WaterDropletThumbView(
                        width: dropletW,
                        height: dropletH,
                        isDragging: isDragging,
                        causticColor: LiquidGlassTokens.aquaCeruleanLight,
                        tintColor: isDragging ? LiquidGlassTokens.aquaCeruleanDeep.opacity(0.28) : nil
                    )
                    .position(x: visualX, y: dropletCenterY)
                    .animation(
                        reduceMotion ? .easeOut(duration: 0.10) : LiquidGlassMotion.sliderSwell,
                        value: isDragging
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isDragging) { _, state, _ in
                            if !isDisabled {
                                state = true
                            }
                        }
                        .onChanged { drag in
                            guard !isDisabled else { return }
                            let rawFraction = (drag.location.x - restDropletW * 0.5) / travel
                            let clamped = min(max(Double(rawFraction), 0.0), 1.0)
                            let nextValue = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
                            if clamped == 0.0 && normalizedFraction > 0.0 {
                                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                            }
                            value = nextValue
                        }
                )
            }
            .frame(height: 24)
        }
        .opacity(isDisabled ? 0.42 : 1.0)
        .allowsHitTesting(!isDisabled)
    }
}
