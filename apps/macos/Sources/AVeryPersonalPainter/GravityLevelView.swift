import AVeryPersonalPainterCore
import SwiftUI

/// Collapsible circular spirit-level micro-control for board tilt / gravity with 1-click 0° reset.
struct GravityLevelView: View {
    let model: StudioModel

    private let dialDiameter: CGFloat = 96

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                ZStack {
                    // Dial well background
                    Circle()
                        .fill(Color.primary.opacity(0.055))

                    // Concentric tilt rings (15°, 30°, 45°)
                    Circle()
                        .stroke(Color.primary.opacity(0.10), lineWidth: 0.75)
                        .frame(width: dialDiameter * 0.34, height: dialDiameter * 0.34)
                    Circle()
                        .stroke(Color.primary.opacity(0.10), lineWidth: 0.75)
                        .frame(width: dialDiameter * 0.67, height: dialDiameter * 0.67)

                    // Hairline crosshairs
                    Rectangle()
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: dialDiameter - 12, height: 0.75)
                    Rectangle()
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: 0.75, height: dialDiameter - 12)

                    // Gravity flow vector from center to bubble
                    Path { path in
                        let center = CGPoint(x: dialDiameter * 0.5, y: dialDiameter * 0.5)
                        let bubble = bubblePosition
                        path.move(to: center)
                        path.addLine(to: bubble)
                    }
                    .stroke(
                        Color.accentColor.opacity(isFlat ? 0.0 : 0.45),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                    )

                    // Center 0° target reticle
                    Circle()
                        .fill(Color.primary.opacity(0.22))
                        .frame(width: 4, height: 4)

                    // Spirit-level bubble
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.white.opacity(0.95),
                                    isFlat
                                        ? Color.secondary.opacity(0.55)
                                        : Color.accentColor.opacity(0.85),
                                ],
                                center: .topLeading,
                                startRadius: 1,
                                endRadius: 11
                            )
                        )
                        .overlay(
                            Circle()
                                .stroke(Color.primary.opacity(0.25), lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                        .frame(width: 14, height: 14)
                        .position(bubblePosition)

                    // Outer bezel
                    Circle()
                        .stroke(Color.primary.opacity(0.16), lineWidth: 1)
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
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)

                    Text(directionLabel)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)

                    Button {
                        withAnimation(.snappy(duration: 0.16)) {
                            model.resetGravity()
                        }
                    } label: {
                        Text("0° Plano")
                            .font(.system(size: 10.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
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
        let radius = (dialDiameter * 0.5) - 9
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
        let radius = (dialDiameter * 0.5) - 9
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
