import Foundation

/// Smooths anomalous touchdown pressure spikes on the first 1–2 samples (~6–12 ms)
/// reported by Apple Pencil via Sidecar or Bluetooth styluses without penalizing normal strokes.
public struct DownSpikeMitigator: Sendable {
    private enum Mode: Sendable {
        case none
        case highTouchdown
        case zeroTouchdown
    }

    private var mode: Mode = .none
    private var strokeStartTime: Double = 0
    private var moveSampleIndex: Int = 0
    private var lastPressure: Float = 0

    public init() {}

    public mutating func reset() {
        mode = .none
        strokeStartTime = 0
        moveSampleIndex = 0
        lastPressure = 0
    }

    public mutating func filter(
        rawPressure: Float,
        phase: StrokePhaseChoice,
        pointerKind: PointerKindChoice,
        timestamp: Double
    ) -> Float {
        let clamped = min(max(rawPressure.isFinite ? rawPressure : 0.0, 0.0), 1.0)
        guard pointerKind.isStylus else {
            return clamped
        }

        if phase == .down {
            strokeStartTime = timestamp
            moveSampleIndex = 0
            if clamped > 0.85 {
                mode = .highTouchdown
                lastPressure = 0.38
                return lastPressure
            } else if clamped <= 0.01 {
                mode = .zeroTouchdown
                lastPressure = 0.06
                return lastPressure
            } else {
                mode = .none
                lastPressure = clamped
                return clamped
            }
        }

        guard phase == .move else {
            if phase == .up || phase == .cancel {
                reset()
            }
            return clamped
        }

        let elapsed = timestamp - strokeStartTime
        guard mode != .none, moveSampleIndex < 2, elapsed <= 0.012 else {
            mode = .none
            lastPressure = clamped
            return clamped
        }

        moveSampleIndex += 1
        let blend: Float = (moveSampleIndex == 1) ? 0.45 : 0.78

        switch mode {
        case .none:
            lastPressure = clamped
        case .highTouchdown:
            lastPressure += (clamped - lastPressure) * blend
        case .zeroTouchdown:
            if clamped - lastPressure > 0.35 {
                lastPressure += (clamped - lastPressure) * blend
            } else {
                lastPressure = clamped
            }
        }

        if moveSampleIndex >= 2 {
            mode = .none
        }
        return min(max(lastPressure, 0.0), 1.0)
    }
}
