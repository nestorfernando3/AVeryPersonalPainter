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
        let waistY = r.minY + h * 0.645

        var path = Path()
        // Sculpted crystal water apex pointing straight up
        path.move(to: CGPoint(x: midX, y: r.minY))

        // Right upper graceful concave-to-convex shoulder down to circular belly waist
        path.addCurve(
            to: CGPoint(x: r.maxX, y: waistY),
            control1: CGPoint(x: midX + w * 0.06, y: r.minY + h * 0.16),
            control2: CGPoint(x: r.maxX, y: r.minY + h * 0.40)
        )

        // Right lower circular belly down to bottom pole
        path.addCurve(
            to: CGPoint(x: midX, y: r.maxY),
            control1: CGPoint(x: r.maxX, y: r.minY + h * 0.85),
            control2: CGPoint(x: midX + w * 0.29, y: r.maxY)
        )

        // Left lower circular belly up to left waist
        path.addCurve(
            to: CGPoint(x: r.minX, y: waistY),
            control1: CGPoint(x: midX - w * 0.29, y: r.maxY),
            control2: CGPoint(x: r.minX, y: r.minY + h * 0.85)
        )

        // Left upper shoulder tapering smoothly back into apex
        path.addCurve(
            to: CGPoint(x: midX, y: r.minY),
            control1: CGPoint(x: r.minX, y: r.minY + h * 0.40),
            control2: CGPoint(x: midX - w * 0.06, y: r.minY + h * 0.16)
        )

        path.closeSubpath()
        return path
    }
}

/// Shared sculpted 3D crystal water-droplet thumb view used by `AtelierSlider` and `AtelierRampSlider`.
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
        let dark = colorScheme == .dark
        let highContrast = colorSchemeContrast == .increased
        let dragging = isDragging

        let bodyContent = Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            guard rect.width > 1, rect.height > 1 else { return }
            let path = shape.path(in: rect)

            // 1. Crystal-clear refractive water base sheen (translucent upper neck, icy sky lower depth)
            context.fill(
                path,
                with: .linearGradient(
                    Gradient(colors: dark
                        ? [
                            Color.white.opacity(dragging ? 0.46 : 0.52),
                            Color(.displayP3, red: 0.72, green: 0.90, blue: 1.0, opacity: 0.24),
                            causticColor.opacity(dragging ? 0.56 : 0.42),
                        ]
                        : [
                            Color.white.opacity(dragging ? 0.82 : 0.90),
                            Color(.displayP3, red: 0.84, green: 0.94, blue: 1.0, opacity: 0.42),
                            causticColor.opacity(dragging ? 0.48 : 0.38),
                        ]
                    ),
                    startPoint: CGPoint(x: rect.midX, y: rect.minY),
                    endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                )
            )

            // 2. Luminous icy-sky lower refractive caustic pool
            context.fill(
                path,
                with: .radialGradient(
                    Gradient(colors: [
                        Color.white.opacity(dark ? 0.34 : 0.68),
                        causticColor.opacity(dark ? (dragging ? 0.72 : 0.56) : (dragging ? 0.62 : 0.48)),
                        Color.clear,
                    ]),
                    center: CGPoint(x: rect.midX + rect.width * 0.04, y: rect.minY + rect.height * 0.76),
                    startRadius: 0.4,
                    endRadius: rect.width * 0.58
                )
            )

            // 3. Soft internal lower-right aqua rim refraction crescent
            var lowerBounce = Path()
            lowerBounce.move(to: CGPoint(x: rect.minX + rect.width * 0.42, y: rect.minY + rect.height * 0.90))
            lowerBounce.addQuadCurve(
                to: CGPoint(x: rect.minX + rect.width * 0.84, y: rect.minY + rect.height * 0.67),
                control: CGPoint(x: rect.minX + rect.width * 0.78, y: rect.minY + rect.height * 0.89)
            )
            context.stroke(
                lowerBounce,
                with: .color(Color.white.opacity(dark ? 0.52 : 0.86)),
                style: StrokeStyle(lineWidth: max(rect.width * 0.085, 0.9), lineCap: .round)
            )

            // 4. Crisp bright white curved crescent specular highlight hugging the upper-left curve
            var crescent = Path()
            crescent.move(to: CGPoint(x: rect.minX + rect.width * 0.36, y: rect.minY + rect.height * 0.32))
            crescent.addQuadCurve(
                to: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.64),
                control: CGPoint(x: rect.minX + rect.width * 0.20, y: rect.minY + rect.height * 0.49)
            )
            context.stroke(
                crescent,
                with: .color(Color.white.opacity(dark ? 0.95 : 1.0)),
                style: StrokeStyle(lineWidth: max(rect.width * 0.145, 1.35), lineCap: .round)
            )

            // 5. Sharp pinpoint crystal sparkle dot below the crescent
            let pinR = max(rect.width * 0.072, 0.85)
            let pinRect = CGRect(
                x: rect.minX + rect.width * 0.30 - pinR,
                y: rect.minY + rect.height * 0.75 - pinR,
                width: pinR * 2,
                height: pinR * 2
            )
            context.fill(Path(ellipseIn: pinRect), with: .color(Color.white.opacity(dark ? 0.84 : 0.98)))
        }
        .frame(width: width, height: height)

        let rimGradient = LinearGradient(
            colors: dark
                ? [
                    Color.white.opacity(highContrast ? 0.92 : (dragging ? 0.88 : 0.76)),
                    causticColor.opacity(0.68),
                    Color(.displayP3, red: 0.44, green: 0.74, blue: 0.95, opacity: 0.56),
                    Color.white.opacity(0.54),
                ]
                : [
                    Color.white.opacity(0.99),
                    Color(.displayP3, red: 0.46, green: 0.68, blue: 0.84, opacity: highContrast ? 0.72 : 0.52),
                    Color(.displayP3, red: 0.26, green: 0.50, blue: 0.70, opacity: highContrast ? 0.78 : 0.56),
                    Color.white.opacity(0.86),
                ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let base: Glass = .clear
            let tinted: Glass = tintColor.map { base.tint($0) } ?? base
            let resolved: Glass = tinted.interactive()

            bodyContent
                .glassEffect(resolved, in: shape)
                .overlay(
                    shape
                        .strokeBorder(rimGradient, lineWidth: dragging ? 1.15 : 0.95)
                        .allowsHitTesting(false)
                )
                .shadow(
                    color: (dragging ? causticColor : Color.black)
                        .opacity(dark ? (dragging ? 0.52 : 0.40) : (dragging ? 0.34 : 0.20)),
                    radius: dragging ? 6.0 : 3.4,
                    y: dragging ? 2.6 : 1.7
                )
                .shadow(
                    color: Color.black.opacity(dark ? 0.30 : 0.11),
                    radius: 1.4,
                    y: 0.9
                )
        } else {
            fallbackDropletBody(bodyContent: bodyContent, shape: shape, rimGradient: rimGradient, dark: dark)
        }
        #else
        fallbackDropletBody(bodyContent: bodyContent, shape: shape, rimGradient: rimGradient, dark: dark)
        #endif
    }

    @ViewBuilder
    private func fallbackDropletBody<Content: View>(
        bodyContent: Content,
        shape: WaterDropletShape,
        rimGradient: LinearGradient,
        dark: Bool
    ) -> some View {
        bodyContent
            .background(
                ZStack {
                    if reduceTransparency {
                        shape.fill(
                            dark
                                ? Color(.displayP3, red: 0.24, green: 0.29, blue: 0.35, opacity: 0.95)
                                : Color(.displayP3, red: 0.95, green: 0.98, blue: 1.0, opacity: 0.96)
                        )
                    } else {
                        shape.fill(.ultraThinMaterial)
                    }
                }
            )
            .overlay(
                shape
                    .strokeBorder(rimGradient, lineWidth: isDragging ? 1.15 : 0.95)
                    .allowsHitTesting(false)
            )
            .shadow(
                color: (isDragging ? causticColor : Color.black)
                    .opacity(dark ? 0.44 : 0.22),
                radius: isDragging ? 5.5 : 3.2,
                y: isDragging ? 2.4 : 1.6
            )
    }
}

/// Discreet floating crystal readout pill displayed only while hovering or dragging compact inline controls.
private struct CompactSliderReadoutPill: View {
    let text: String
    let colorScheme: ColorScheme

    var body: some View {
        Text(text)
            .font(LiquidGlassTokens.Typography.monoCaptionSemibold)
            .monospacedDigit()
            .foregroundStyle(.primary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        colorScheme == .dark
                            ? Color(.displayP3, red: 0.14, green: 0.16, blue: 0.20, opacity: 0.88)
                            : Color.white.opacity(0.88)
                    )
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark
                            ? Color.white.opacity(0.28)
                            : Color(.displayP3, red: 0.56, green: 0.68, blue: 0.80, opacity: 0.38),
                        lineWidth: 0.75
                    )
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.38 : 0.12), radius: 4, y: 1.5)
            .allowsHitTesting(false)
    }
}

/// Reference box tracking haptic detent crossings without triggering extra SwiftUI body invalidations.
@MainActor
private final class SliderDetentTracker {
    var isInDetent: Bool = false
    var lastFraction: Double? = nil

    func reset() {
        isInDetent = false
        lastFraction = nil
    }
}

/// Reference box tracking smooth return to 0° flat on `AtelierRampSlider`.
@MainActor
private final class RampZeroDetentTracker {
    var wasAboveFlatThreshold: Bool = false
    var isDragActive: Bool = false

    func reset() {
        wasAboveFlatThreshold = false
        isDragActive = false
    }
}

/// Tactile AQUA • Atelier Liquid Glass artist slider:
/// sculpted recessed crystal channel (`8.5pt` primary / `5.5pt` compact inline), soft luminous
/// translucent icy-sky water fill with meniscus gleam, optional tactile landmark detent tick, and a
/// gleaming 3D vertical crystal water droplet (`17×23pt` rest, `20×27pt` dragging; `11.5×15.5pt` compact inline)
/// with 1:1 tracking.
struct AtelierSlider: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var style: AtelierSliderStyle
    var isDisabled: Bool
    var thumbStyle: AtelierSliderThumbStyle
    var compactInline: Bool
    var showValueReadoutOnHoverOnly: Bool
    var detentValue: Double?
    var accessibilityValueText: String?
    var onEditingChanged: ((Bool) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @GestureState private var isDragging: Bool = false
    @FocusState private var isFocused: Bool

    private var _isHovering = SwiftUI.State<Bool>(initialValue: false)
    private var _detentTracker = SwiftUI.State<SliderDetentTracker>(initialValue: SliderDetentTracker())

    private var isHovering: Bool {
        get { _isHovering.wrappedValue }
        nonmutating set { _isHovering.wrappedValue = newValue }
    }

    init(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        style: AtelierSliderStyle = .ink,
        isDisabled: Bool = false,
        thumbStyle: AtelierSliderThumbStyle = .waterDroplet,
        compactInline: Bool = false,
        showValueReadoutOnHoverOnly: Bool = false,
        detentValue: Double? = nil,
        accessibilityValueText: String? = nil,
        onEditingChanged: ((Bool) -> Void)? = nil
    ) {
        self.title = title
        self.valueText = valueText
        self._value = value
        self.range = range
        self.style = style
        self.isDisabled = isDisabled
        self.thumbStyle = thumbStyle
        self.compactInline = compactInline
        self.showValueReadoutOnHoverOnly = showValueReadoutOnHoverOnly
        self.detentValue = detentValue
        self.accessibilityValueText = accessibilityValueText
        self.onEditingChanged = onEditingChanged
    }

    private var resolvedAccessibilityValue: String {
        if let accessibilityValueText, !accessibilityValueText.isEmpty {
            return accessibilityValueText
        }
        if !valueText.isEmpty {
            return valueText
        }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }

    private func adjustBySteps(_ steps: Double, fine: Bool = false) {
        guard !isDisabled else { return }
        let span = max(range.upperBound - range.lowerBound, 1e-6)
        let increment = span / (fine ? 100.0 : 20.0)
        let target = min(max(value + steps * increment, range.lowerBound), range.upperBound)
        onEditingChanged?(true)
        value = target
        onEditingChanged?(false)
    }

    private func setBoundaryValue(_ target: Double) {
        guard !isDisabled else { return }
        let clamped = min(max(target, range.lowerBound), range.upperBound)
        onEditingChanged?(true)
        value = clamped
        onEditingChanged?(false)
    }

    private var normalizedFraction: Double {
        let span = max(range.upperBound - range.lowerBound, 1e-6)
        return min(max((value - range.lowerBound) / span, 0.0), 1.0)
    }

    private var detentFraction: Double? {
        guard let detentValue else { return nil }
        let span = max(range.upperBound - range.lowerBound, 1e-6)
        guard detentValue >= range.lowerBound, detentValue <= range.upperBound else { return nil }
        return (detentValue - range.lowerBound) / span
    }

    var body: some View {
        Group {
            if compactInline {
                compactInlineBody
            } else {
                stackedBody
            }
        }
        .opacity(isDisabled ? 0.42 : 1.0)
        .allowsHitTesting(!isDisabled)
        .focusable(!isDisabled)
        .focused($isFocused)
        .onKeyPress(
            keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end],
            phases: [.down, .repeat]
        ) { press in
            guard !isDisabled else { return .ignored }
            let fine = press.modifiers.contains(.shift)
            switch press.key {
            case .leftArrow, .downArrow:
                adjustBySteps(-1, fine: fine)
                return .handled
            case .rightArrow, .upArrow:
                adjustBySteps(1, fine: fine)
                return .handled
            case .home:
                setBoundaryValue(range.lowerBound)
                return .handled
            case .end:
                setBoundaryValue(range.upperBound)
                return .handled
            default:
                return .ignored
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(resolvedAccessibilityValue)
        .accessibilityHint(
            isDisabled
                ? StudioL10n.string("Desactivado para el útil actual")
                : StudioL10n.string("Usa las flechas del teclado o VoiceOver para ajustar el valor")
        )
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                adjustBySteps(1)
            case .decrement:
                adjustBySteps(-1)
            @unknown default:
                break
            }
        }
        .onHover { hovering in
            if reduceMotion {
                isHovering = hovering
            } else {
                withAnimation(LiquidGlassMotion.hoverEase) {
                    isHovering = hovering
                }
            }
        }
        .onChange(of: isDragging) { _, editing in
            if !editing {
                _detentTracker.wrappedValue.reset()
            }
            onEditingChanged?(editing)
        }
    }

    // MARK: - Layouts

    private var stackedBody: some View {
        let readoutVisible = !showValueReadoutOnHoverOnly || isHovering || isDragging || isFocused

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(LiquidGlassTokens.Typography.labelMedium)
                    .foregroundStyle(isDisabled ? .tertiary : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                Spacer(minLength: 6)
                Text(valueText)
                    .font(LiquidGlassTokens.Typography.monoBadge)
                    .monospacedDigit()
                    .foregroundStyle(isDisabled ? .tertiary : .secondary)
                    .opacity(showValueReadoutOnHoverOnly ? (readoutVisible ? 0.85 : 0.0) : 1.0)
                    .animation(reduceMotion ? nil : LiquidGlassMotion.hoverEase, value: readoutVisible)
            }

            sliderTrackControl(
                trackHeight: 8.5,
                restThumbWidth: thumbStyle == .waterDroplet ? 17.0 : 22.0,
                activeThumbWidth: reduceMotion
                    ? (thumbStyle == .waterDroplet ? 17.0 : 22.0)
                    : (thumbStyle == .waterDroplet ? 20.0 : 31.0),
                restThumbHeight: thumbStyle == .waterDroplet ? 23.0 : 14.0,
                activeThumbHeight: reduceMotion
                    ? (thumbStyle == .waterDroplet ? 23.0 : 14.0)
                    : (thumbStyle == .waterDroplet ? 27.0 : 17.5)
            )
            .frame(height: thumbStyle == .waterDroplet ? 26 : 20)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    LiquidGlassTokens.accentForeground(for: colorScheme).opacity(isFocused ? 0.82 : 0.0),
                    lineWidth: 1.5
                )
                .padding(-3)
                .allowsHitTesting(false)
        )
    }

    private var compactInlineBody: some View {
        let showFloatingPill = showValueReadoutOnHoverOnly && (isHovering || isDragging || isFocused)

        return HStack(alignment: .center, spacing: 6) {
            Text(title)
                .font(LiquidGlassTokens.Typography.compactMedium)
                .foregroundStyle(isDisabled ? .tertiary : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            Spacer(minLength: 0)

            if !showValueReadoutOnHoverOnly {
                Text(valueText)
                    .font(LiquidGlassTokens.Typography.monoCaptionSemibold)
                    .monospacedDigit()
                    .foregroundStyle(isDisabled ? .tertiary : .secondary)
            }

            sliderTrackControl(
                trackHeight: 5.5,
                restThumbWidth: thumbStyle == .waterDroplet ? 11.5 : 16.0,
                activeThumbWidth: reduceMotion
                    ? (thumbStyle == .waterDroplet ? 11.5 : 16.0)
                    : (thumbStyle == .waterDroplet ? 13.5 : 21.0),
                restThumbHeight: thumbStyle == .waterDroplet ? 15.5 : 11.5,
                activeThumbHeight: reduceMotion
                    ? (thumbStyle == .waterDroplet ? 15.5 : 11.5)
                    : (thumbStyle == .waterDroplet ? 18.0 : 14.0)
            )
            .frame(width: 94, height: 19)
            .overlay(alignment: .topTrailing) {
                if showFloatingPill {
                    CompactSliderReadoutPill(text: valueText, colorScheme: colorScheme)
                        .offset(y: -18)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .animation(reduceMotion ? nil : LiquidGlassMotion.hoverEase, value: showFloatingPill)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    LiquidGlassTokens.accentForeground(for: colorScheme).opacity(isFocused ? 0.82 : 0.0),
                    lineWidth: 1.5
                )
                .padding(-3)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Sculpted Frosted Crystal Channel & Droplet Track

    private func sliderTrackControl(
        trackHeight: CGFloat,
        restThumbWidth: CGFloat,
        activeThumbWidth: CGFloat,
        restThumbHeight: CGFloat,
        activeThumbHeight: CGFloat
    ) -> some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let thumbWidth: CGFloat = isDragging ? activeThumbWidth : restThumbWidth
            let thumbHeight: CGFloat = isDragging ? activeThumbHeight : restThumbHeight

            // Anchor travel range to `restThumbWidth` so value never jumps on pointer-down,
            // while visually clamping the swollen crystal thumb cleanly inside bounds.
            // Compact inline tracks inset thumb travel by 1pt so the droplet never overshoots its right edge.
            let edgeInset: CGFloat = compactInline ? 1.0 : 0.0
            let travel = max(width - restThumbWidth - edgeInset * 2, 1)
            let thumbMinX = edgeInset + restThumbWidth * 0.5
            let rawCenterX = thumbMinX + CGFloat(normalizedFraction) * travel
            let visualCenterX = min(
                max(rawCenterX, edgeInset + thumbWidth * 0.5),
                width - edgeInset - thumbWidth * 0.5
            )
            let fillWidth = normalizedFraction <= 0.001 ? 0 : max(rawCenterX, trackHeight)

            ZStack(alignment: .leading) {
                // Sculpted translucent frosted concave crystal groove
                Capsule(style: .continuous)
                    .fill(unfilledChannelGradient)
                    .frame(height: trackHeight)
                    .overlay(
                        // Concave inner upper trough depth shadow
                        Capsule(style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.black.opacity(colorScheme == .dark ? 0.36 : 0.11),
                                        Color.clear,
                                    ],
                                    startPoint: .top,
                                    endPoint: UnitPoint(x: 0.5, y: 0.58)
                                )
                            )
                            .allowsHitTesting(false)
                    )
                    .overlay(
                        // Crisp concave groove bevel: subtle dark upper rim + luminous white bottom lip
                        Capsule(style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: colorScheme == .dark
                                        ? [
                                            Color.black.opacity(0.50),
                                            Color.white.opacity(0.08),
                                            Color.white.opacity(0.28),
                                        ]
                                        : [
                                            Color(.displayP3, red: 0.54, green: 0.60, blue: 0.67, opacity: 0.38),
                                            Color(.displayP3, red: 0.72, green: 0.78, blue: 0.84, opacity: 0.24),
                                            Color.white.opacity(0.95),
                                        ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: compactInline ? 0.8 : 0.95
                            )
                            .allowsHitTesting(false)
                    )

                // Soft luminous translucent fluid fill with glossy white top meniscus gleam
                if fillWidth > 0 {
                    let clampedFillW = min(fillWidth, width)
                    Capsule(style: .continuous)
                        .fill(fillGradient)
                        .frame(width: clampedFillW, height: trackHeight)
                        .overlay(
                            // Glossy top water-meniscus gleam running along upper 46% of filled crystal tube
                            Capsule(style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(colorScheme == .dark ? 0.44 : 0.68),
                                            Color.white.opacity(colorScheme == .dark ? 0.12 : 0.18),
                                            Color.clear,
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .padding(.horizontal, 1.5)
                                .padding(.top, 0.8)
                                .frame(width: clampedFillW, height: trackHeight * 0.54),
                            alignment: .top
                        )
                        .overlay(
                            // Delicate glowing lower crystal edge highlight
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(colorScheme == .dark ? 0.32 : 0.65),
                                            Color.clear,
                                            Color.white.opacity(colorScheme == .dark ? 0.22 : 0.52),
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.7
                                )
                                .allowsHitTesting(false)
                        )
                        .shadow(
                            color: glowAccentColor.opacity(isDragging ? 0.38 : 0.16),
                            radius: isDragging ? 5.5 : 2.2,
                            y: 0
                        )
                }

                // Whisper-subtle 2×5pt vertical crystal landmark detent tick inside recessed track
                if let detentFrac = detentFraction {
                    let detentX = thumbMinX + CGFloat(detentFrac) * travel
                    let coveredByFill = normalizedFraction >= detentFrac
                    Capsule(style: .continuous)
                        .fill(
                            coveredByFill
                                ? LinearGradient(
                                    colors: [
                                        Color.white.opacity(colorScheme == .dark ? 0.62 : 0.84),
                                        Color.white.opacity(colorScheme == .dark ? 0.28 : 0.44),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                : LinearGradient(
                                    colors: colorScheme == .dark
                                        ? [
                                            Color.white.opacity(0.40),
                                            Color.white.opacity(0.18),
                                        ]
                                        : [
                                            Color(.displayP3, red: 0.36, green: 0.44, blue: 0.54, opacity: 0.36),
                                            Color.white.opacity(0.75),
                                        ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                        )
                        .frame(width: 2, height: 5)
                        .position(x: detentX, y: proxy.size.height * 0.5)
                        .allowsHitTesting(false)
                }

                // Refractive crystal thumb (3D vertical water droplet or magnifying capsule lens)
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
                .position(
                    x: visualCenterX,
                    y: proxy.size.height * 0.5 - (thumbStyle == .waterDroplet ? 0.8 : 0)
                )
                .animation(
                    reduceMotion ? nil : LiquidGlassMotion.sliderSwell,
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
                        let rawFraction = (drag.location.x - thumbMinX) / travel
                        let clamped = min(max(Double(rawFraction), 0.0), 1.0)
                        applyDragFraction(clamped, fireHaptics: true)
                    }
                    .onEnded { drag in
                        guard !isDisabled else { return }
                        let rawFraction = (drag.location.x - thumbMinX) / travel
                        let clamped = min(max(Double(rawFraction), 0.0), 1.0)
                        applyDragFraction(clamped, fireHaptics: false)
                        _detentTracker.wrappedValue.reset()
                    }
            )
        }
    }

    private func applyDragFraction(_ clamped: Double, fireHaptics: Bool) {
        let span = range.upperBound - range.lowerBound
        guard let detentValue, let detentFrac = detentFraction else {
            value = range.lowerBound + clamped * span
            return
        }

        let detentThreshold = 0.015
        let tracker = _detentTracker.wrappedValue
        let withinDetent = abs(clamped - detentFrac) <= detentThreshold

        if withinDetent {
            if fireHaptics {
                let isFirstDragEvent = tracker.lastFraction == nil
                let startedAlreadyAtDetent = isFirstDragEvent && abs(normalizedFraction - detentFrac) <= detentThreshold
                if !tracker.isInDetent && !startedAlreadyAtDetent {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                }
            }
            tracker.isInDetent = true
            tracker.lastFraction = clamped
            value = detentValue
        } else {
            if fireHaptics,
               !tracker.isInDetent,
               let prev = tracker.lastFraction,
               (prev < detentFrac && clamped > detentFrac) || (prev > detentFrac && clamped < detentFrac)
            {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            }
            tracker.isInDetent = false
            tracker.lastFraction = clamped
            value = range.lowerBound + clamped * span
        }
    }

    private var unfilledChannelGradient: LinearGradient {
        if colorScheme == .dark {
            return LinearGradient(
                colors: [
                    Color(.displayP3, red: 0.14, green: 0.16, blue: 0.20, opacity: reduceTransparency ? 0.78 : 0.44),
                    Color(.displayP3, red: 0.22, green: 0.25, blue: 0.30, opacity: reduceTransparency ? 0.78 : 0.36),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color(.displayP3, red: 0.78, green: 0.81, blue: 0.85, opacity: reduceTransparency ? 0.55 : 0.34),
                    Color(.displayP3, red: 0.90, green: 0.93, blue: 0.96, opacity: reduceTransparency ? 0.65 : 0.48),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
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
                        Color(.displayP3, red: 0.56, green: 0.58, blue: 0.62, opacity: 0.66),
                        Color(.displayP3, red: 0.82, green: 0.84, blue: 0.88, opacity: 0.88),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            } else {
                return LinearGradient(
                    colors: [
                        Color(.displayP3, red: 0.52, green: 0.56, blue: 0.60, opacity: 0.54),
                        Color(.displayP3, red: 0.30, green: 0.34, blue: 0.38, opacity: 0.76),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }

        case .water:
            if colorScheme == .dark {
                return LinearGradient(
                    colors: [
                        Color(.displayP3, red: 0.34, green: 0.74, blue: 0.96, opacity: 0.72),
                        Color(.displayP3, red: 0.56, green: 0.88, blue: 1.0, opacity: 0.88),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            } else {
                return LinearGradient(
                    colors: [
                        Color(.displayP3, red: 0.72, green: 0.91, blue: 0.99, opacity: 0.76),
                        Color(.displayP3, red: 0.44, green: 0.79, blue: 0.97, opacity: 0.88),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }

        case .pigment(let swatch):
            return LinearGradient(
                colors: [
                    swatch.opacity(colorScheme == .dark ? 0.44 : 0.40),
                    swatch.opacity(colorScheme == .dark ? 0.86 : 0.80),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

        case .warmth:
            return LinearGradient(
                colors: [
                    Color(.displayP3, red: 0.84, green: 0.91, blue: 0.98, opacity: 0.82),
                    Color(.displayP3, red: 0.94, green: 0.78, blue: 0.54, opacity: 0.88),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }

    private var dropletCausticColor: Color {
        switch style {
        case .water:
            return Color(.displayP3, red: 0.58, green: 0.86, blue: 0.99, opacity: 1.0)
        case .pigment(let swatch):
            return swatch
        case .warmth:
            return AtelierPalette.amberUnsaved
        case .ink:
            return Color(.displayP3, red: 0.66, green: 0.86, blue: 0.98, opacity: 0.85)
        }
    }

    private var thumbTintColor: Color? {
        switch style {
        case .water:
            return Color(.displayP3, red: 0.44, green: 0.79, blue: 0.97, opacity: 0.28)
        case .pigment(let swatch):
            return swatch.opacity(0.24)
        case .ink, .warmth:
            return nil
        }
    }

    private var glowAccentColor: Color {
        switch style {
        case .water:
            return Color(.displayP3, red: 0.44, green: 0.79, blue: 0.97, opacity: 1.0)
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

/// Translucent rising right-triangle wedge sloping upward left-to-right with crisp rounded vertices.
private struct RampWedgeShape: Shape {
    func path(in rect: CGRect) -> Path {
        guard rect.width > 2, rect.height > 2 else { return Path() }

        let corner: CGFloat = min(1.8, rect.height * 0.14)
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
/// translucent right-triangle crystal glass wedge (`94×15pt` compact inline or full-width stacked)
/// with soft translucent icy-blue liquid fill rising smoothly to the droplet, gleaming white/silver
/// Fresnel glass outline, and a miniature 3D crystal water droplet riding the rising hypotenuse.
struct AtelierRampSlider: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var isDisabled: Bool
    var compactInline: Bool
    var showValueReadoutOnHoverOnly: Bool
    var accessibilityValueText: String?
    var onTitleTap: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @GestureState private var isDragging: Bool = false
    @FocusState private var isFocused: Bool

    private var _isHovering = SwiftUI.State<Bool>(initialValue: false)
    private var _isTitleHovering = SwiftUI.State<Bool>(initialValue: false)
    private var _zeroDetentTracker = SwiftUI.State<RampZeroDetentTracker>(initialValue: RampZeroDetentTracker())

    private var isHovering: Bool {
        get { _isHovering.wrappedValue }
        nonmutating set { _isHovering.wrappedValue = newValue }
    }

    private var isTitleHovering: Bool {
        get { _isTitleHovering.wrappedValue }
        nonmutating set { _isTitleHovering.wrappedValue = newValue }
    }

    init(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        isDisabled: Bool = false,
        compactInline: Bool = false,
        showValueReadoutOnHoverOnly: Bool = false,
        accessibilityValueText: String? = nil,
        onTitleTap: (() -> Void)? = nil
    ) {
        self.title = title
        self.valueText = valueText
        self._value = value
        self.range = range
        self.isDisabled = isDisabled
        self.compactInline = compactInline
        self.showValueReadoutOnHoverOnly = showValueReadoutOnHoverOnly
        self.accessibilityValueText = accessibilityValueText
        self.onTitleTap = onTitleTap
    }

    private var resolvedAccessibilityValue: String {
        if let accessibilityValueText, !accessibilityValueText.isEmpty {
            return accessibilityValueText
        }
        if !valueText.isEmpty {
            return valueText
        }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }

    private func adjustBySteps(_ steps: Double, fine: Bool = false) {
        guard !isDisabled else { return }
        let span = max(range.upperBound - range.lowerBound, 1e-6)
        let increment = span / (fine ? 100.0 : 20.0)
        let candidate = min(max(value + steps * increment, range.lowerBound), range.upperBound)
        if candidate < range.lowerBound + span * 0.005 {
            value = range.lowerBound
        } else {
            value = candidate
        }
    }

    private var normalizedFraction: Double {
        let span = max(range.upperBound - range.lowerBound, 1e-6)
        return min(max((value - range.lowerBound) / span, 0.0), 1.0)
    }

    var body: some View {
        Group {
            if compactInline {
                compactInlineBody
            } else {
                stackedBody
            }
        }
        .opacity(isDisabled ? 0.42 : 1.0)
        .allowsHitTesting(!isDisabled)
        .focusable(!isDisabled)
        .focused($isFocused)
        .onKeyPress(
            keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end, .return],
            phases: [.down, .repeat]
        ) { press in
            guard !isDisabled else { return .ignored }
            let fine = press.modifiers.contains(.shift)
            switch press.key {
            case .leftArrow, .downArrow:
                adjustBySteps(-1, fine: fine)
                return .handled
            case .rightArrow, .upArrow:
                adjustBySteps(1, fine: fine)
                return .handled
            case .home:
                value = range.lowerBound
                return .handled
            case .end:
                value = range.upperBound
                return .handled
            case .return:
                if press.phase == .down, let onTitleTap {
                    onTitleTap()
                    return .handled
                }
                return .ignored
            default:
                return .ignored
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(resolvedAccessibilityValue)
        .accessibilityHint(
            onTitleTap != nil
                ? StudioL10n.string("Usa las flechas para inclinar o pulsa Intro para abrir el nivel de gravedad 360 grados")
                : StudioL10n.string("Usa las flechas del teclado o VoiceOver para ajustar el valor")
        )
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                adjustBySteps(1)
            case .decrement:
                adjustBySteps(-1)
            @unknown default:
                break
            }
        }
        .accessibilityAction(named: Text(StudioL10n.string("Abrir nivel de gravedad 360°"))) {
            onTitleTap?()
        }
        .onHover { hovering in
            if reduceMotion {
                isHovering = hovering
            } else {
                withAnimation(LiquidGlassMotion.hoverEase) {
                    isHovering = hovering
                }
            }
        }
        .onChange(of: isDragging) { _, editing in
            if !editing {
                _zeroDetentTracker.wrappedValue.reset()
            }
        }
    }

    // MARK: - Title View (Optional Tap Action)

    @ViewBuilder
    private func titleLabel(fontSize: CGFloat) -> some View {
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme)

        if let onTitleTap {
            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                onTitleTap()
            } label: {
                Text(title)
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(isDisabled ? AnyShapeStyle(.tertiary) : (isTitleHovering ? AnyShapeStyle(accent) : AnyShapeStyle(.primary)))
                    .underline(isTitleHovering, color: accent.opacity(0.45))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isTitleHovering = hovering
            }
        } else {
            Text(title)
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(isDisabled ? .tertiary : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    // MARK: - Layouts

    private var stackedBody: some View {
        let readoutVisible = !showValueReadoutOnHoverOnly || isHovering || isDragging || isFocused

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                titleLabel(fontSize: 11)
                Spacer(minLength: 6)
                Text(valueText)
                    .font(LiquidGlassTokens.Typography.monoBadge)
                    .monospacedDigit()
                    .foregroundStyle(isDisabled ? .tertiary : .secondary)
                    .opacity(showValueReadoutOnHoverOnly ? (readoutVisible ? 0.85 : 0.0) : 1.0)
                    .animation(reduceMotion ? nil : LiquidGlassMotion.hoverEase, value: readoutVisible)
            }

            rampWedgeControl(
                rampHeight: 16.0,
                restDropletW: 13.0,
                activeDropletW: reduceMotion ? 13.0 : 15.5,
                restDropletH: 17.5,
                activeDropletH: reduceMotion ? 17.5 : 21.0
            )
            .frame(height: 25)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    LiquidGlassTokens.accentForeground(for: colorScheme).opacity(isFocused ? 0.82 : 0.0),
                    lineWidth: 1.5
                )
                .padding(-3)
                .allowsHitTesting(false)
        )
    }

    private var compactInlineBody: some View {
        let showFloatingPill = showValueReadoutOnHoverOnly && (isHovering || isDragging || isFocused)

        return HStack(alignment: .center, spacing: 6) {
            titleLabel(fontSize: 10.5)

            Spacer(minLength: 0)

            if !showValueReadoutOnHoverOnly {
                Text(valueText)
                    .font(LiquidGlassTokens.Typography.monoCaptionSemibold)
                    .monospacedDigit()
                    .foregroundStyle(isDisabled ? .tertiary : .secondary)
            }

            rampWedgeControl(
                rampHeight: 15.0,
                restDropletW: 11.5,
                activeDropletW: reduceMotion ? 11.5 : 13.5,
                restDropletH: 15.5,
                activeDropletH: reduceMotion ? 15.5 : 18.0
            )
            .frame(width: 94, height: 20)
            .overlay(alignment: .topTrailing) {
                if showFloatingPill {
                    CompactSliderReadoutPill(text: valueText, colorScheme: colorScheme)
                        .offset(y: -18)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .animation(reduceMotion ? nil : LiquidGlassMotion.hoverEase, value: showFloatingPill)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    LiquidGlassTokens.accentForeground(for: colorScheme).opacity(isFocused ? 0.82 : 0.0),
                    lineWidth: 1.5
                )
                .padding(-3)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Rising Crystal Triangle Ramp Control

    private func rampWedgeControl(
        rampHeight: CGFloat,
        restDropletW: CGFloat,
        activeDropletW: CGFloat,
        restDropletH: CGFloat,
        activeDropletH: CGFloat
    ) -> some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let controlHeight = proxy.size.height
            let rampBottomY = controlHeight - 1.5
            let rampTopY = rampBottomY - rampHeight

            let dropletW: CGFloat = isDragging ? activeDropletW : restDropletW
            let dropletH: CGFloat = isDragging ? activeDropletH : restDropletH

            let travel = max(width - restDropletW, 1)
            let rawX = restDropletW * 0.5 + CGFloat(normalizedFraction) * travel
            let visualX = min(max(rawX, dropletW * 0.5), width - dropletW * 0.5)
            let fillExtentX = normalizedFraction <= 0.001 ? 0 : (normalizedFraction >= 0.999 ? width : rawX)

            // Exact hypotenuse height directly at `rawX`
            let slopeProgress = min(max(rawX / width, 0), 1)
            let slopeYAtIndicator = rampBottomY - slopeProgress * rampHeight
            let dropletCenterY = min(
                max(slopeYAtIndicator - 1.2, dropletH * 0.5),
                controlHeight - dropletH * 0.5
            )

            ZStack(alignment: .topLeading) {
                // Translucent rising right-triangle crystal glass wedge
                ZStack(alignment: .leading) {
                    RampWedgeShape()
                        .fill(
                            colorScheme == .dark
                                ? LinearGradient(
                                    colors: [
                                        Color(.displayP3, red: 0.16, green: 0.19, blue: 0.24, opacity: reduceTransparency ? 0.78 : 0.42),
                                        Color(.displayP3, red: 0.22, green: 0.26, blue: 0.32, opacity: reduceTransparency ? 0.78 : 0.34),
                                    ],
                                    startPoint: .topTrailing,
                                    endPoint: .bottomLeading
                                )
                                : LinearGradient(
                                    colors: [
                                        Color.white.opacity(reduceTransparency ? 0.74 : 0.52),
                                        Color(.displayP3, red: 0.84, green: 0.88, blue: 0.93, opacity: reduceTransparency ? 0.65 : 0.34),
                                    ],
                                    startPoint: .topTrailing,
                                    endPoint: .bottomLeading
                                )
                        )

                    // Soft translucent icy-blue liquid fill rising smoothly to the droplet position
                    if fillExtentX > 0 {
                        Color.clear
                            .overlay(alignment: .leading) {
                                Rectangle()
                                    .fill(
                                        LinearGradient(
                                            colors: colorScheme == .dark
                                                ? [
                                                    Color(.displayP3, red: 0.34, green: 0.74, blue: 0.96, opacity: 0.68),
                                                    Color(.displayP3, red: 0.56, green: 0.88, blue: 1.0, opacity: 0.84),
                                                ]
                                                : [
                                                    Color(.displayP3, red: 0.72, green: 0.91, blue: 0.99, opacity: 0.74),
                                                    Color(.displayP3, red: 0.44, green: 0.79, blue: 0.97, opacity: 0.86),
                                                ],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .overlay(
                                        LinearGradient(
                                            colors: [Color.white.opacity(colorScheme == .dark ? 0.38 : 0.56), Color.clear],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .frame(width: min(fillExtentX, width), height: rampHeight)
                            }
                            .frame(width: width, height: rampHeight)
                            .clipShape(RampWedgeShape())
                    }

                    // Crisp hairline crystal vertical meniscus marker at the active slope position
                    if normalizedFraction > 0.01 {
                        let barHeight = max(rampBottomY - slopeYAtIndicator, 1.5)
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(colorScheme == .dark ? 0.92 : 0.98),
                                        Color(.displayP3, red: 0.64, green: 0.89, blue: 0.99, opacity: 0.65),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 1.0, height: barHeight)
                            .position(x: rawX, y: rampHeight - barHeight * 0.5)
                    }

                    // Gleaming white/silver Fresnel glass outline tracing the triangular wedge
                    RampWedgeShape()
                        .stroke(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [
                                        Color.white.opacity(colorSchemeContrast == .increased ? 0.64 : 0.48),
                                        Color(.displayP3, red: 0.64, green: 0.84, blue: 0.98, opacity: 0.28),
                                        Color.white.opacity(0.32),
                                    ]
                                    : [
                                        Color(.displayP3, red: 0.44, green: 0.56, blue: 0.68, opacity: colorSchemeContrast == .increased ? 0.62 : 0.42),
                                        Color.white.opacity(0.96),
                                        Color(.displayP3, red: 0.58, green: 0.70, blue: 0.80, opacity: 0.44),
                                    ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: colorSchemeContrast == .increased ? 1.15 : 0.95
                        )
                }
                .frame(width: width, height: rampHeight)
                .offset(y: rampTopY)

                // Miniature 3D crystal water droplet riding smoothly along the rising hypotenuse
                WaterDropletThumbView(
                    width: dropletW,
                    height: dropletH,
                    isDragging: isDragging,
                    causticColor: Color(.displayP3, red: 0.58, green: 0.86, blue: 0.99, opacity: 1.0),
                    tintColor: isDragging ? Color(.displayP3, red: 0.44, green: 0.79, blue: 0.97, opacity: 0.28) : nil
                )
                .position(x: visualX, y: dropletCenterY)
                .animation(
                    reduceMotion ? nil : LiquidGlassMotion.sliderSwell,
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
                        let tracker = _zeroDetentTracker.wrappedValue
                        if !tracker.isDragActive {
                            tracker.isDragActive = true
                            tracker.wasAboveFlatThreshold = normalizedFraction >= 0.015
                        }

                        if clamped < 0.015 {
                            if tracker.wasAboveFlatThreshold {
                                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                                tracker.wasAboveFlatThreshold = false
                            }
                            value = range.lowerBound
                        } else {
                            tracker.wasAboveFlatThreshold = true
                            value = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
                        }
                    }
                    .onEnded { drag in
                        guard !isDisabled else { return }
                        let rawFraction = (drag.location.x - restDropletW * 0.5) / travel
                        let clamped = min(max(Double(rawFraction), 0.0), 1.0)
                        value = clamped < 0.015
                            ? range.lowerBound
                            : range.lowerBound + clamped * (range.upperBound - range.lowerBound)
                        _zeroDetentTracker.wrappedValue.reset()
                    }
            )
        }
    }
}
