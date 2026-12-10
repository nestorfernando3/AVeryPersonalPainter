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
        scheme == .dark
            ? Color(.displayP3, red: 0.14, green: 0.135, blue: 0.128, opacity: 0.52)
            : Color(.displayP3, red: 0.975, green: 0.968, blue: 0.952, opacity: 0.58)
    }

    static func topEdgeSpecular(for scheme: ColorScheme) -> LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(scheme == .dark ? 0.14 : 0.68),
                Color.primary.opacity(scheme == .dark ? 0.12 : 0.09),
                Color.primary.opacity(scheme == .dark ? 0.18 : 0.13),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static func recessedTrack(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.10)
            : Color(.displayP3, red: 0.32, green: 0.29, blue: 0.24, opacity: 0.11)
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

// MARK: - Bespoke Tactile Atelier Slider

enum AtelierSliderStyle {
    case ink
    case water
    case pigment(Color)
    case warmth
}

/// Tactile artist slider replacing stock macOS sliders: warm linen/obsidian recessed track,
/// semantic fluid fill gradient, glazed porcelain circular thumb, and continuous 1:1 drag response.
struct AtelierSlider: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var style: AtelierSliderStyle = .ink
    var isDisabled: Bool = false

    @Environment(\.colorScheme) private var colorScheme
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
                let thumbDiameter: CGFloat = isDragging ? 16.5 : 14.5
                let travel = max(width - thumbDiameter, 1)
                let thumbCenterX = thumbDiameter * 0.5 + CGFloat(normalizedFraction) * travel

                ZStack(alignment: .leading) {
                    // Recessed linen/obsidian track
                    Capsule(style: .continuous)
                        .fill(AtelierPalette.recessedTrack(for: colorScheme))
                        .frame(height: 7)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color.black.opacity(colorScheme == .dark ? 0.34 : 0.08), lineWidth: 0.75)
                        )

                    // Fluid semantic fill
                    Capsule(style: .continuous)
                        .fill(fillGradient)
                        .frame(width: max(thumbCenterX, 7), height: 7)
                        .overlay(
                            Capsule(style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.28), Color.clear],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(width: max(thumbCenterX, 7), height: 3.5),
                            alignment: .top
                        )

                    // Glazed porcelain thumb
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.white,
                                    AtelierPalette.porcelainLight,
                                    Color(.displayP3, red: 0.90, green: 0.89, blue: 0.86, opacity: 1.0),
                                ],
                                center: UnitPoint(x: 0.35, y: 0.28),
                                startRadius: 1,
                                endRadius: 10
                            )
                        )
                        .frame(width: thumbDiameter, height: thumbDiameter)
                        .overlay(
                            Circle()
                                .strokeBorder(thumbRimColor, lineWidth: isDragging ? 1.4 : 0.9)
                        )
                        .shadow(color: .black.opacity(isDragging ? 0.28 : 0.18), radius: isDragging ? 4.5 : 2.5, y: 1.2)
                        .position(x: thumbCenterX, y: proxy.size.height * 0.5)
                        .animation(.snappy(duration: 0.12), value: isDragging)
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
                            let rawFraction = (drag.location.x - thumbDiameter * 0.5) / travel
                            let clamped = min(max(Double(rawFraction), 0.0), 1.0)
                            value = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
                        }
                )
            }
            .frame(height: 18)
        }
        .opacity(isDisabled ? 0.42 : 1.0)
        .allowsHitTesting(!isDisabled)
    }

    private var fillGradient: LinearGradient {
        switch style {
        case .ink:
            if colorScheme == .dark {
                return LinearGradient(
                    colors: [
                        Color(.displayP3, red: 0.56, green: 0.54, blue: 0.50, opacity: 0.78),
                        Color(.displayP3, red: 0.82, green: 0.79, blue: 0.74, opacity: 0.95),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            } else {
                return LinearGradient(
                    colors: [
                        Color(.displayP3, red: 0.36, green: 0.34, blue: 0.31, opacity: 0.62),
                        Color(.displayP3, red: 0.20, green: 0.19, blue: 0.17, opacity: 0.88),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }

        case .water:
            return LinearGradient(
                colors: [
                    Color(.displayP3, red: 0.54, green: 0.84, blue: 0.98, opacity: 0.65),
                    AtelierPalette.ceruleanWet,
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

        case .pigment(let swatch):
            return LinearGradient(
                colors: [
                    swatch.opacity(0.42),
                    swatch.opacity(0.95),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

        case .warmth:
            return LinearGradient(
                colors: [
                    Color(.displayP3, red: 0.90, green: 0.93, blue: 0.96, opacity: 0.92),
                    Color(.displayP3, red: 0.92, green: 0.78, blue: 0.54, opacity: 0.96),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }

    private var thumbRimColor: Color {
        switch style {
        case .water:
            return AtelierPalette.ceruleanWet.opacity(isDragging ? 0.85 : 0.45)
        case .pigment(let swatch):
            return swatch.opacity(isDragging ? 0.85 : 0.42)
        case .ink, .warmth:
            return Color.black.opacity(isDragging ? 0.30 : 0.16)
        }
    }
}
