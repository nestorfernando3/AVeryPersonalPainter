import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Reference box tracking center-deadzone haptic pull-in without extra SwiftUI body invalidations.
@MainActor
private final class GravityDeadzoneTracker {
    var wasTilted: Bool = false
    var isDragActive: Bool = false

    func reset() {
        wasTilted = false
        isDragActive = false
    }
}

/// Collapsible 360° circular crystal Liquid Glass spirit-level micro-control for board tilt / gravity
/// with horological cardinal micro-markers, adaptive cerulean flow vector, refractive meniscus bubble,
/// and tactile 0° deadzone + 1-click reset.
struct GravityLevelView: View {
    let model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isDialFocused: Bool

    private var _deadzoneTracker = SwiftUI.State<GravityDeadzoneTracker>(initialValue: GravityDeadzoneTracker())

    private let dialDiameter: CGFloat = 98

    init(model: StudioModel) {
        self.model = model
    }

    var body: some View {
        let flowAccent = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        let center = CGPoint(x: dialDiameter * 0.5, y: dialDiameter * 0.5)
        let cardinalInset: CGFloat = 8.5

        VStack(spacing: 8) {
            HStack(spacing: 12) {
                ZStack {
                    // Recessed optical glass dial basin
                    Circle()
                        .fill(LiquidGlassTokens.recessedTrough(for: colorScheme))
                        .overlay(
                            Circle()
                                .strokeBorder(LiquidGlassTokens.recessedStroke(for: colorScheme), lineWidth: 0.9)
                        )

                    // Concentric tilt rings (15°, 30°)
                    Circle()
                        .stroke(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.75)
                        .frame(width: dialDiameter * 0.34, height: dialDiameter * 0.34)
                    Circle()
                        .stroke(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.75)
                        .frame(width: dialDiameter * 0.67, height: dialDiameter * 0.67)

                    // Trimmed horological crosshairs stopping cleanly inside cardinal micro-markers
                    Rectangle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.09))
                        .frame(width: dialDiameter - 30, height: 0.75)
                    Rectangle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.09))
                        .frame(width: 0.75, height: dialDiameter - 30)

                    // Subtle 45° intercardinal radial degree micro-ticks along perimeter bezel
                    ForEach([45.0, 135.0, 225.0, 315.0], id: \.self) { angle in
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.13))
                            .frame(width: 0.9, height: 3.4)
                            .offset(y: -(dialDiameter * 0.5 - 4.4))
                            .rotationEffect(.degrees(angle))
                    }

                    // Crisp subtle cardinal micro-markers tucked neatly inside perimeter ring
                    Group {
                        Text(StudioL10n.string("N"))
                            .position(x: center.x, y: cardinalInset)
                        Text(StudioL10n.string("S"))
                            .position(x: center.x, y: dialDiameter - cardinalInset)
                        Text(StudioL10n.string("E"))
                            .position(x: dialDiameter - cardinalInset, y: center.y)
                        Text(StudioL10n.string("O"))
                            .position(x: cardinalInset, y: center.y)
                    }
                    .font(LiquidGlassTokens.Typography.roundedChip)
                    .foregroundStyle(.secondary.opacity(colorScheme == .dark ? 0.78 : 0.72))
                    .allowsHitTesting(false)

                    // Adaptive Dark/Light cerulean gravity flow vector from center to bubble
                    Path { path in
                        path.move(to: center)
                        path.addLine(to: bubblePosition)
                    }
                    .stroke(
                        LinearGradient(
                            colors: [
                                flowAccent.opacity(colorScheme == .dark ? 0.28 : 0.24),
                                flowAccent.opacity(colorScheme == .dark ? 0.88 : 0.72),
                            ],
                            startPoint: UnitPoint(
                                x: center.x / dialDiameter,
                                y: center.y / dialDiameter
                            ),
                            endPoint: UnitPoint(
                                x: bubblePosition.x / dialDiameter,
                                y: bubblePosition.y / dialDiameter
                            )
                        ),
                        style: StrokeStyle(lineWidth: 1.75, lineCap: .round)
                    )
                    .opacity(isFlat ? 0.0 : 1.0)

                    // Calibrated center 0° target reticle
                    Circle()
                        .stroke(
                            isFlat
                                ? flowAccent.opacity(colorScheme == .dark ? 0.42 : 0.34)
                                : Color.primary.opacity(colorScheme == .dark ? 0.20 : 0.16),
                            lineWidth: 0.7
                        )
                        .frame(width: 8, height: 8)
                    Circle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.30 : 0.24))
                        .frame(width: 3.2, height: 3.2)

                    // Subtle luminous concentric aura behind active crystal meniscus bubble
                    if !isFlat {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        flowAccent.opacity(colorScheme == .dark ? 0.42 : 0.26),
                                        flowAccent.opacity(colorScheme == .dark ? 0.14 : 0.08),
                                        Color.clear,
                                    ],
                                    center: .center,
                                    startRadius: 3.5,
                                    endRadius: 13.5
                                )
                            )
                            .frame(width: 27, height: 27)
                            .position(bubblePosition)
                            .allowsHitTesting(false)
                    }

                    // Refractive crystal liquid spirit-level meniscus bubble with dual top-left specular pinpoint
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        Color.white.opacity(0.96),
                                        isFlat
                                            ? Color.secondary.opacity(colorScheme == .dark ? 0.46 : 0.38)
                                            : flowAccent.opacity(colorScheme == .dark ? 0.88 : 0.82),
                                    ],
                                    center: UnitPoint(x: 0.32, y: 0.26),
                                    startRadius: 0.8,
                                    endRadius: 10.5
                                )
                            )

                        // Primary top-left specular pinpoint sheen
                        Ellipse()
                            .fill(Color.white.opacity(0.98))
                            .frame(width: 3.6, height: 2.3)
                            .rotationEffect(.degrees(-30))
                            .offset(x: -2.4, y: -2.7)

                        // Secondary sharp micro-pinpoint crystal sparkle
                        Circle()
                            .fill(Color.white.opacity(0.90))
                            .frame(width: 1.45, height: 1.45)
                            .offset(x: -3.7, y: 0.1)
                    }
                    .frame(width: 15, height: 15)
                    .liquidGlassLens(
                        in: Circle(),
                        tint: isFlat ? nil : flowAccent.opacity(colorScheme == .dark ? 0.36 : 0.28),
                        interactive: false,
                        isProminent: !isFlat
                    )
                    .position(bubblePosition)

                    // Outer Fresnel specular rim
                    Circle()
                        .strokeBorder(
                            isDialFocused
                                ? AnyShapeStyle(flowAccent)
                                : AnyShapeStyle(LiquidGlassTokens.bezelRim(for: colorScheme)),
                            lineWidth: isDialFocused ? 1.8 : 1.0
                        )
                }
                .frame(width: dialDiameter, height: dialDiameter)
                .contentShape(Circle())
                .focusable()
                .focused($isDialFocused)
                .onKeyPress(
                    keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .home],
                    phases: [.down, .repeat]
                ) { press in
                    let step: Float = press.modifiers.contains(.shift) ? 0.05 : 0.15
                    switch press.key {
                    case .leftArrow:
                        model.setGravity(x: model.gravityX - step, y: model.gravityY)
                        return .handled
                    case .rightArrow:
                        model.setGravity(x: model.gravityX + step, y: model.gravityY)
                        return .handled
                    case .upArrow:
                        model.setGravity(x: model.gravityX, y: model.gravityY - step)
                        return .handled
                    case .downArrow:
                        model.setGravity(x: model.gravityX, y: model.gravityY + step)
                        return .handled
                    case .home:
                        model.resetGravity()
                        return .handled
                    default:
                        return .ignored
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            updateTilt(from: value.location)
                        }
                        .onEnded { _ in
                            _deadzoneTracker.wrappedValue.reset()
                        }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(StudioL10n.string("Nivel de inclinación del soporte"))
                .accessibilityValue("\(angleLabel), \(directionLabel)")
                .accessibilityHint(StudioL10n.string("Usa las flechas para inclinar el soporte en 360 grados o Inicio para nivelar a 0 grados"))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment:
                        model.setGravityTiltFraction(model.gravityTiltFraction + 0.1)
                    case .decrement:
                        model.setGravityTiltFraction(model.gravityTiltFraction - 0.1)
                    @unknown default:
                        break
                    }
                }
                .accessibilityAction(named: Text(StudioL10n.string("Restablecer a 0° plano"))) {
                    model.resetGravity()
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(angleLabel)
                        .font(LiquidGlassTokens.Typography.controlTitle)
                        .monospacedDigit()
                        .foregroundStyle(.primary)

                    Text(directionLabel)
                        .font(LiquidGlassTokens.Typography.caption)
                        .foregroundStyle(.secondary)

                    Button {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                        if reduceMotion {
                            model.resetGravity()
                        } else {
                            withAnimation(LiquidGlassMotion.lensSpring) {
                                model.resetGravity()
                            }
                        }
                    } label: {
                        Text(StudioL10n.string("0° Plano"))
                            .font(LiquidGlassTokens.Typography.compactMedium)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3)
                    }
                    .liquidGlassNativeButton(prominent: false)
                    .controlSize(.mini)
                    .disabled(isFlat)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.top, 4)
    }

    private var isFlat: Bool {
        hypot(model.gravityX, model.gravityY) < 0.02
    }

    private var bubblePosition: CGPoint {
        let radius = (dialDiameter * 0.5) - 9.5
        let cx = dialDiameter * 0.5 + CGFloat(model.gravityX) * radius
        let cy = dialDiameter * 0.5 + CGFloat(model.gravityY) * radius
        return CGPoint(x: cx, y: cy)
    }

    private var angleLabel: String {
        let deg = Int(model.gravityAngleDegrees.rounded())
        return "\(deg)°"
    }

    private var directionLabel: String {
        if isFlat {
            return StudioL10n.string("Soporte horizontal")
        }
        let angle = atan2(Double(model.gravityY), Double(model.gravityX)) * 180.0 / .pi
        switch angle {
        case -22.5..<22.5: return StudioL10n.string("Escurre hacia E")
        case 22.5..<67.5: return StudioL10n.string("Escurre hacia SE")
        case 67.5..<112.5: return StudioL10n.string("Escurre hacia S")
        case 112.5..<157.5: return StudioL10n.string("Escurre hacia SO")
        case -67.5..<(-22.5): return StudioL10n.string("Escurre hacia NE")
        case -112.5..<(-67.5): return StudioL10n.string("Escurre hacia N")
        case -157.5..<(-112.5): return StudioL10n.string("Escurre hacia NO")
        default: return StudioL10n.string("Escurre hacia O")
        }
    }

    private func updateTilt(from location: CGPoint) {
        let tracker = _deadzoneTracker.wrappedValue
        if !tracker.isDragActive {
            tracker.isDragActive = true
            tracker.wasTilted = !isFlat
        }

        let radius = (dialDiameter * 0.5) - 9.5
        let nx = Float((location.x - dialDiameter * 0.5) / radius)
        let ny = Float((location.y - dialDiameter * 0.5) / radius)
        let mag = hypot(nx, ny)
        if mag < 0.08 {
            if tracker.wasTilted {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                tracker.wasTilted = false
            }
            model.resetGravity()
        } else {
            tracker.wasTilted = true
            model.setGravity(x: nx, y: ny)
        }
    }
}
