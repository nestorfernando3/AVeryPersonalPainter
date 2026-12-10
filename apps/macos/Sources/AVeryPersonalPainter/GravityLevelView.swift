import AVeryPersonalPainterCore
import SwiftUI

/// Collapsible circular crystal Liquid Glass spirit-level micro-control for board tilt / gravity
/// with a refractive meniscus bubble and 1-click 0° reset.
struct GravityLevelView: View {
    let model: StudioModel
    @Environment(\.colorScheme) private var colorScheme

    private let dialDiameter: CGFloat = 98

    var body: some View {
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

                    // Concentric tilt rings (15°, 30°, 45°)
                    Circle()
                        .stroke(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.75)
                        .frame(width: dialDiameter * 0.34, height: dialDiameter * 0.34)
                    Circle()
                        .stroke(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.75)
                        .frame(width: dialDiameter * 0.67, height: dialDiameter * 0.67)

                    // Hairline crosshairs
                    Rectangle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.09))
                        .frame(width: dialDiameter - 12, height: 0.75)
                    Rectangle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.09))
                        .frame(width: 0.75, height: dialDiameter - 12)

                    // Gravity flow vector from center to bubble
                    Path { path in
                        let center = CGPoint(x: dialDiameter * 0.5, y: dialDiameter * 0.5)
                        let bubble = bubblePosition
                        path.move(to: center)
                        path.addLine(to: bubble)
                    }
                    .stroke(
                        AtelierPalette.ceruleanWet.opacity(isFlat ? 0.0 : 0.58),
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round)
                    )

                    // Center 0° target reticle
                    Circle()
                        .fill(Color.primary.opacity(0.26))
                        .frame(width: 4, height: 4)

                    // Refractive crystal liquid spirit-level bubble
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.white.opacity(0.95),
                                    isFlat
                                        ? Color.secondary.opacity(0.42)
                                        : AtelierPalette.ceruleanWet.opacity(0.86),
                                ],
                                center: UnitPoint(x: 0.32, y: 0.26),
                                startRadius: 1,
                                endRadius: 11
                            )
                        )
                        .frame(width: 15, height: 15)
                        .liquidGlassLens(
                            in: Circle(),
                            tint: isFlat ? nil : AtelierPalette.ceruleanWet.opacity(0.32),
                            interactive: false,
                            isProminent: !isFlat
                        )
                        .position(bubblePosition)

                    // Outer Fresnel specular rim
                    Circle()
                        .strokeBorder(LiquidGlassTokens.bezelRim(for: colorScheme), lineWidth: 1.0)
                }
                .frame(width: dialDiameter, height: dialDiameter)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            updateTilt(from: value.location)
                        }
                )
                .accessibilityLabel("Nivel de inclinación del soporte")

                VStack(alignment: .leading, spacing: 6) {
                    Text(angleLabel)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)

                    Text(directionLabel)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)

                    Button {
                        withAnimation(LiquidGlassMotion.lensSpring) {
                            model.resetGravity()
                        }
                    } label: {
                        Text("0° Plano")
                            .font(.system(size: 10.5, weight: .medium))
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
            return "Soporte horizontal"
        }
        let angle = atan2(Double(model.gravityY), Double(model.gravityX)) * 180.0 / .pi
        switch angle {
        case -22.5..<22.5: return "Escurre hacia E"
        case 22.5..<67.5: return "Escurre hacia SE"
        case 67.5..<112.5: return "Escurre hacia S"
        case 112.5..<157.5: return "Escurre hacia SO"
        case -67.5..<(-22.5): return "Escurre hacia NE"
        case -112.5..<(-67.5): return "Escurre hacia N"
        case -157.5..<(-112.5): return "Escurre hacia NO"
        default: return "Escurre hacia O"
        }
    }

    private func updateTilt(from location: CGPoint) {
        let radius = (dialDiameter * 0.5) - 9.5
        let nx = Float((location.x - dialDiameter * 0.5) / radius)
        let ny = Float((location.y - dialDiameter * 0.5) / radius)
        let mag = hypot(nx, ny)
        if mag < 0.08 {
            model.resetGravity()
        } else {
            model.setGravity(x: nx, y: ny)
        }
    }
}
