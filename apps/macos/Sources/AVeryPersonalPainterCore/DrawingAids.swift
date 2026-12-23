import CoreGraphics
import Foundation
import Observation

/// Stroke symmetry around the centre of the sheet (`engine_set_symmetry`).
public enum StrokeSymmetryChoice: String, CaseIterable, Identifiable, Sendable {
    case off
    case vertical
    case horizontal
    case quad
    case radial6
    case radial8
    case radial12

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .off: StudioL10n.string("Sin simetría")
        case .vertical: StudioL10n.string("Eje vertical")
        case .horizontal: StudioL10n.string("Eje horizontal")
        case .quad: StudioL10n.string("Dos ejes")
        case .radial6: StudioL10n.string("Radial de 6")
        case .radial8: StudioL10n.string("Radial de 8")
        case .radial12: StudioL10n.string("Radial de 12")
        }
    }

    public var ffiMode: UInt32 {
        switch self {
        case .off: 0
        case .vertical: 1
        case .horizontal: 2
        case .quad: 3
        case .radial6, .radial8, .radial12: 4
        }
    }

    public var radialSegments: Int {
        switch self {
        case .radial6: 6
        case .radial8: 8
        case .radial12: 12
        default: 0
        }
    }

    /// Axis segments in canvas pixels, clipped to the sheet.
    public func axisLines(in canvas: CGSize) -> [GuideLine] {
        let center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        let angles: [Double] = switch self {
        case .off: []
        case .vertical: [.pi / 2]
        case .horizontal: [0]
        case .quad: [0, .pi / 2]
        case .radial6, .radial8, .radial12:
            (0..<radialSegments / 2).map { Double($0) * 2 * .pi / Double(radialSegments) }
        }
        return angles.compactMap { GuideLine.throughSheet(point: center, angle: $0, canvas: canvas) }
    }
}

public struct GuideLine: Equatable, Sendable {
    public var start: CGPoint
    public var end: CGPoint

    /// The part of an infinite line that lies on the sheet, or `nil` when it misses the sheet.
    public static func throughSheet(point: CGPoint, angle: Double, canvas: CGSize) -> GuideLine? {
        let dx = cos(angle)
        let dy = sin(angle)
        var near = -Double.infinity
        var far = Double.infinity
        for (origin, delta, limit) in [
            (Double(point.x), dx, Double(canvas.width)),
            (Double(point.y), dy, Double(canvas.height)),
        ] {
            if abs(delta) < 1e-9 {
                if origin < 0 || origin > limit { return nil }
                continue
            }
            let a = -origin / delta
            let b = (limit - origin) / delta
            near = max(near, min(a, b))
            far = min(far, max(a, b))
        }
        guard near.isFinite, far.isFinite, far - near > 1 else { return nil }
        return GuideLine(
            start: CGPoint(x: point.x + near * dx, y: point.y + near * dy),
            end: CGPoint(x: point.x + far * dx, y: point.y + far * dy)
        )
    }
}

public enum PerspectiveGuideChoice: Int, CaseIterable, Identifiable, Sendable {
    case off = 0
    case onePoint = 1
    case twoPoint = 2
    case threePoint = 3

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .off: StudioL10n.string("Sin guías")
        case .onePoint: StudioL10n.string("Un punto de fuga")
        case .twoPoint: StudioL10n.string("Dos puntos de fuga")
        case .threePoint: StudioL10n.string("Tres puntos de fuga")
        }
    }

    /// Default vanishing points as fractions of the sheet. They may lie outside it.
    var defaultPoints: [CGPoint] {
        switch self {
        case .off: []
        case .onePoint: [CGPoint(x: 0.5, y: 0.42)]
        case .twoPoint: [CGPoint(x: -0.15, y: 0.42), CGPoint(x: 1.15, y: 0.42)]
        case .threePoint: [CGPoint(x: -0.15, y: 0.42), CGPoint(x: 1.15, y: 0.42), CGPoint(x: 0.5, y: 1.9)]
        }
    }
}

/// On-screen drawing aids. They guide the hand and are never painted, saved or exported.
@MainActor
@Observable
public final class DrawingAids {
    public static let vanishingPointRange: ClosedRange<Double> = -3.0...4.0
    static let raysPerPoint = 36

    public var symmetry: StrokeSymmetryChoice = .off {
        didSet { if oldValue != symmetry { onSymmetryChanged?(symmetry) } }
    }

    public var perspective: PerspectiveGuideChoice = .off {
        didSet {
            guard oldValue != perspective else { return }
            vanishingPoints = perspective.defaultPoints
            if perspective == .off { isEditingPerspective = false }
        }
    }

    public private(set) var vanishingPoints: [CGPoint] = []
    public var isEditingPerspective: Bool = false

    @ObservationIgnored
    var onSymmetryChanged: ((StrokeSymmetryChoice) -> Void)?

    public init() {}

    public func resetVanishingPoints() {
        vanishingPoints = perspective.defaultPoints
    }

    public func moveVanishingPoint(_ index: Int, toCanvas point: CGPoint, canvas: CGSize) {
        guard vanishingPoints.indices.contains(index), canvas.width > 0, canvas.height > 0,
              point.x.isFinite, point.y.isFinite else { return }
        let range = Self.vanishingPointRange
        vanishingPoints[index] = CGPoint(
            x: min(max(point.x / canvas.width, range.lowerBound), range.upperBound),
            y: min(max(point.y / canvas.height, range.lowerBound), range.upperBound)
        )
    }

    public func canvasPosition(of index: Int, canvas: CGSize) -> CGPoint {
        let point = vanishingPoints[index]
        return CGPoint(x: point.x * canvas.width, y: point.y * canvas.height)
    }

    /// Horizon through the first two vanishing points, or level through a single one.
    public func horizon(in canvas: CGSize) -> GuideLine? {
        guard !vanishingPoints.isEmpty else { return nil }
        let first = canvasPosition(of: 0, canvas: canvas)
        var angle = 0.0
        if vanishingPoints.count > 1 {
            let second = canvasPosition(of: 1, canvas: canvas)
            if hypot(second.x - first.x, second.y - first.y) > 1 {
                angle = atan2(second.y - first.y, second.x - first.x)
            }
        }
        return GuideLine.throughSheet(point: first, angle: angle, canvas: canvas)
    }

    public func rays(from index: Int, in canvas: CGSize) -> [GuideLine] {
        let origin = canvasPosition(of: index, canvas: canvas)
        return (0..<Self.raysPerPoint).compactMap { k in
            GuideLine.throughSheet(
                point: origin,
                angle: Double(k) * .pi / Double(Self.raysPerPoint),
                canvas: canvas
            )
        }
    }
}
