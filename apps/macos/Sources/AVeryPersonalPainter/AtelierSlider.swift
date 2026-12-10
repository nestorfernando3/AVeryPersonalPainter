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
        ZStack {
            kind.swatchTint

            if let nsImage = PaperTextureCache.shared.image(for: kind) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            }

            // Subtle warmth tint glaze so live warmth adjustments reflect tactually
            if resolvedWarmth > 0.35 {
                Color(.displayP3, red: 0.94, green: 0.80, blue: 0.56, opacity: Double((resolvedWarmth - 0.35) * 0.24))
            } else if resolvedWarmth < 0.25 {
                Color(.displayP3, red: 0.90, green: 0.95, blue: 1.0, opacity: Double((0.25 - resolvedWarmth) * 0.22))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.black.opacity(0.12), lineWidth: 0.7)
        )
    }
}

// MARK: - Bespoke Refractive Liquid Glass Atelier Slider

enum AtelierSliderStyle {
    case ink
    case water
    case pigment(Color)
    case warmth
}

/// Tactile Liquid Glass artist slider inspired by `liquidglass.onemorethink.dev`:
/// translucent recessed channel, semantic Display P3 fluid fill with meniscus sheen,
/// and a crystal glass droplet lens thumb that swells gently into a wide magnifying capsule on drag
/// with 1:1 continuous tracking (zero grab jump).
struct AtelierSlider: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var style: AtelierSliderStyle = .ink
    var isDisabled: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @GestureState private var isDragging: Bool = false

    private var normalizedFraction: Double {
        let span = max(range.upperBound - range.lowerBound, 1e-6)
        return min(max((value - range.lowerBound) / span, 0.0), 1.0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isDisabled ? .tertiary : .primary)
                Spacer(minLength: 6)
                Text(valueText)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(isDisabled ? .tertiary : .secondary)
            }

            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                let restThumbWidth: CGFloat = 22
                let activeThumbWidth: CGFloat = reduceMotion ? 22 : 31
                let thumbWidth: CGFloat = isDragging ? activeThumbWidth : restThumbWidth
                let thumbHeight: CGFloat = isDragging && !reduceMotion ? 17.5 : 14.0

                // Keep travel range anchored to `restThumbWidth` so value never jumps on pointer-down,
                // while visually clamping the swollen lens inside the slider bounds.
                let travel = max(width - restThumbWidth, 1)
                let rawCenterX = restThumbWidth * 0.5 + CGFloat(normalizedFraction) * travel
                let visualCenterX = min(max(rawCenterX, thumbWidth * 0.5), width - thumbWidth * 0.5)
                let fillWidth = max(rawCenterX, 7)

                ZStack(alignment: .leading) {
                    // Recessed translucent liquid channel
                    Capsule(style: .continuous)
                        .fill(LiquidGlassTokens.recessedTrough(for: colorScheme, reduceTransparency: reduceTransparency))
                        .frame(height: 7)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(LiquidGlassTokens.recessedStroke(for: colorScheme), lineWidth: 0.75)
                        )

                    // Semantic fluid fill with glossy top meniscus sheen
                    Capsule(style: .continuous)
                        .fill(fillGradient)
                        .frame(width: min(fillWidth, width), height: 7)
                        .overlay(
                            Capsule(style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.42), Color.clear],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(width: min(fillWidth, width), height: 3.5),
                            alignment: .top
                        )
                        .shadow(
                            color: glowAccentColor.opacity(isDragging ? 0.32 : 0.0),
                            radius: isDragging ? 5 : 0,
                            y: 0
                        )

                    // Refractive crystal droplet lens thumb (swells into wide magnifying capsule on drag)
                    sliderGlassLensThumb(width: thumbWidth, height: thumbHeight)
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
                )
            }
            .frame(height: 19)
        }
        .opacity(isDisabled ? 0.42 : 1.0)
        .allowsHitTesting(!isDisabled)
    }

    @ViewBuilder
    private func sliderGlassLensThumb(width: CGFloat, height: CGFloat) -> some View {
        let shape = Capsule(style: .continuous)
        ZStack {
            // Subtle optical core sheen: crisp crystal pill at rest, magnifying clear lens while dragging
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

            // Upper curved lens catchlight ribbon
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
                    Color(.displayP3, red: 0.52, green: 0.84, blue: 0.99, opacity: 0.70),
                    AtelierPalette.ceruleanWet,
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

    private var thumbTintColor: Color? {
        switch style {
        case .water:
            return AtelierPalette.ceruleanWet.opacity(0.28)
        case .pigment(let swatch):
            return swatch.opacity(0.26)
        case .ink, .warmth:
            return nil
        }
    }

    private var glowAccentColor: Color {
        switch style {
        case .water:
            return AtelierPalette.ceruleanWet
        case .pigment(let swatch):
            return swatch
        case .warmth:
            return AtelierPalette.amberUnsaved
        case .ink:
            return colorScheme == .dark ? .white : .black
        }
    }
}
