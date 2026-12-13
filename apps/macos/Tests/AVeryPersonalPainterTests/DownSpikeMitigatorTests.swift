import Foundation
import Testing
@testable import AVeryPersonalPainterCore

@Suite("DownSpikeMitigator Stylus Filtering")
struct DownSpikeMitigatorTests {
    @Test("High touchdown (> 0.85) is damped on down and blended over first 2 samples within 12 ms")
    func highTouchdownDampedOverTwoSamples() {
        var mitigator = DownSpikeMitigator()

        // Touchdown spike at 0.96 -> clamped down to 0.38
        let p0 = mitigator.filter(rawPressure: 0.96, phase: .down, pointerKind: .pen, timestamp: 10.000)
        #expect(abs(p0 - 0.38) < 1e-5)

        // Move #1 at +4 ms: blend 0.45 toward 0.60 -> 0.38 + (0.60 - 0.38) * 0.45 = 0.479
        let p1 = mitigator.filter(rawPressure: 0.60, phase: .move, pointerKind: .pen, timestamp: 10.004)
        let expected1: Float = 0.38 + (0.60 - 0.38) * 0.45
        #expect(abs(p1 - expected1) < 1e-5)

        // Move #2 at +8 ms: blend 0.78 toward 0.50 -> p1 + (0.50 - p1) * 0.78
        let p2 = mitigator.filter(rawPressure: 0.50, phase: .move, pointerKind: .pen, timestamp: 10.008)
        let expected2: Float = expected1 + (0.50 - expected1) * 0.78
        #expect(abs(p2 - expected2) < 1e-5)

        // Move #3 at +11 ms: mitigation complete, exact passthrough
        let p3 = mitigator.filter(rawPressure: 0.92, phase: .move, pointerKind: .pen, timestamp: 10.011)
        #expect(abs(p3 - 0.92) < 1e-5)
    }

    @Test("High touchdown mitigation expires automatically after 12 ms window")
    func highTouchdownExpiresAfterWindow() {
        var mitigator = DownSpikeMitigator()
        _ = mitigator.filter(rawPressure: 0.99, phase: .down, pointerKind: .pen, timestamp: 2.000)

        // First move arrives at +15 ms (> 12 ms) -> direct passthrough
        let p1 = mitigator.filter(rawPressure: 0.74, phase: .move, pointerKind: .pen, timestamp: 2.015)
        #expect(abs(p1 - 0.74) < 1e-5)
    }

    @Test("Zero touchdown followed by sudden pressure jump (> 0.35) is smoothed")
    func zeroTouchdownJumpSmoothing() {
        var mitigator = DownSpikeMitigator()

        // Zero touchdown -> lifted softly to 0.06
        let p0 = mitigator.filter(rawPressure: 0.0, phase: .down, pointerKind: .pen, timestamp: 5.000)
        #expect(abs(p0 - 0.06) < 1e-5)

        // Sudden jump to 0.86 (delta 0.80 > 0.35) -> blended at 0.45
        let p1 = mitigator.filter(rawPressure: 0.86, phase: .move, pointerKind: .pen, timestamp: 5.004)
        let expected1: Float = 0.06 + (0.86 - 0.06) * 0.45 // 0.42
        #expect(abs(p1 - expected1) < 1e-5)
        #expect(p1 < 0.86)

        // Second jump to 0.92 (delta 0.50 > 0.35) -> blended at 0.78
        let p2 = mitigator.filter(rawPressure: 0.92, phase: .move, pointerKind: .pen, timestamp: 5.008)
        let expected2: Float = expected1 + (0.92 - expected1) * 0.78
        #expect(abs(p2 - expected2) < 1e-5)

        // Third sample -> direct passthrough
        let p3 = mitigator.filter(rawPressure: 0.95, phase: .move, pointerKind: .pen, timestamp: 5.011)
        #expect(abs(p3 - 0.95) < 1e-5)
    }

    @Test("Zero touchdown with gentle ramp (<= 0.35 delta) passes through directly")
    func zeroTouchdownGentleRampPassthrough() {
        var mitigator = DownSpikeMitigator()
        let p0 = mitigator.filter(rawPressure: 0.005, phase: .down, pointerKind: .eraser, timestamp: 1.000)
        #expect(abs(p0 - 0.06) < 1e-5)

        let p1 = mitigator.filter(rawPressure: 0.20, phase: .move, pointerKind: .eraser, timestamp: 1.004)
        #expect(abs(p1 - 0.20) < 1e-5)
    }

    @Test("Normal stylus ramp passes through completely untouched")
    func normalStylusRampPassthrough() {
        var mitigator = DownSpikeMitigator()
        let sequence: [(StrokePhaseChoice, Float, Double)] = [
            (.down, 0.22, 1.000),
            (.move, 0.38, 1.004),
            (.move, 0.57, 1.008),
            (.move, 0.81, 1.012),
            (.move, 0.94, 1.016),
            (.up, 0.0, 1.020),
        ]
        for (phase, raw, ts) in sequence {
            let filtered = mitigator.filter(rawPressure: raw, phase: phase, pointerKind: .pen, timestamp: ts)
            #expect(abs(filtered - raw) < 1e-6)
        }
    }

    @Test("Mouse and trackpad bypass spike mitigation completely", arguments: [PointerKindChoice.mouse, PointerKindChoice.trackpad])
    func mouseAndTrackpadBypass(pointer: PointerKindChoice) {
        var mitigator = DownSpikeMitigator()

        let downHigh = mitigator.filter(rawPressure: 0.98, phase: .down, pointerKind: pointer, timestamp: 3.000)
        #expect(abs(downHigh - 0.98) < 1e-6)

        let downZero = mitigator.filter(rawPressure: 0.0, phase: .down, pointerKind: pointer, timestamp: 3.002)
        #expect(abs(downZero - 0.0) < 1e-6)

        let move = mitigator.filter(rawPressure: 0.75, phase: .move, pointerKind: pointer, timestamp: 3.004)
        #expect(abs(move - 0.75) < 1e-6)
    }

    @Test("Non-finite and out-of-range pressures are safely clamped")
    func clampsInvalidValues() {
        var mitigator = DownSpikeMitigator()
        #expect(mitigator.filter(rawPressure: .nan, phase: .move, pointerKind: .mouse, timestamp: 0) == 0.0)
        #expect(mitigator.filter(rawPressure: -0.4, phase: .move, pointerKind: .mouse, timestamp: 0) == 0.0)
        #expect(mitigator.filter(rawPressure: 2.5, phase: .move, pointerKind: .mouse, timestamp: 0) == 1.0)
    }
}
