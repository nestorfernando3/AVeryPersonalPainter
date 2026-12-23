import CoreGraphics
import Testing
@testable import AVeryPersonalPainterCore

@Suite("Drawing Aids & Print Layout")
@MainActor
struct DrawingAidsTests {
    private let canvas = CGSize(width: 2000, height: 1000)

    @Test("Guide lines are clipped to the sheet, and lines that miss it are dropped")
    func guideClipping() throws {
        let inside = try #require(GuideLine.throughSheet(point: CGPoint(x: 500, y: 300), angle: 0, canvas: canvas))
        #expect(inside.start == CGPoint(x: 0, y: 300))
        #expect(inside.end == CGPoint(x: 2000, y: 300))
        #expect(GuideLine.throughSheet(point: CGPoint(x: 500, y: -50), angle: 0, canvas: canvas) == nil)
    }

    @Test("Perspective modes place, move and reset their vanishing points")
    func vanishingPoints() throws {
        let aids = DrawingAids()
        for choice in PerspectiveGuideChoice.allCases {
            aids.perspective = choice
            #expect(aids.vanishingPoints.count == choice.rawValue)
        }
        aids.perspective = .twoPoint
        let level = try #require(aids.horizon(in: canvas))
        #expect(abs(level.start.y - level.end.y) < 1e-6)
        #expect(aids.rays(from: 0, in: canvas).count > 4)

        aids.moveVanishingPoint(0, toCanvas: CGPoint(x: 1e9, y: 500), canvas: canvas)
        #expect(aids.vanishingPoints[0] == CGPoint(x: 4, y: 0.5))
        aids.moveVanishingPoint(9, toCanvas: .zero, canvas: canvas)
        aids.resetVanishingPoints()
        #expect(aids.vanishingPoints == PerspectiveGuideChoice.twoPoint.defaultPoints)

        aids.isEditingPerspective = true
        aids.perspective = .off
        #expect(!aids.isEditingPerspective)
    }

    @Test("Symmetry shows one line per axis and maps to the engine modes")
    func symmetryAxes() {
        #expect(StrokeSymmetryChoice.off.axisLines(in: canvas).isEmpty)
        #expect(StrokeSymmetryChoice.vertical.axisLines(in: canvas).count == 1)
        #expect(StrokeSymmetryChoice.quad.axisLines(in: canvas).count == 2)
        #expect(StrokeSymmetryChoice.radial8.axisLines(in: canvas).count == 4)
        #expect(StrokeSymmetryChoice.radial12.ffiMode == 4)
        #expect(StrokeSymmetryChoice.radial12.radialSegments == 12)
    }

    @Test("Artwork prints at its physical size and only shrinks when it does not fit")
    func printLayout() {
        let a4 = PrintLayout.naturalSize(preset: .a4Portrait300, pixels: CGSize(width: 2480, height: 3508))
        #expect(abs(a4.height - 841.89) < 0.1)
        let small = PrintLayout.artworkRect(
            natural: CGSize(width: 100, height: 50),
            printable: CGSize(width: 500, height: 700)
        )
        #expect(small == CGRect(x: 200, y: 325, width: 100, height: 50))
        let large = PrintLayout.artworkRect(natural: a4, printable: CGSize(width: 500, height: 600))
        #expect(large.width <= 500 && large.height <= 600)
        #expect(abs(large.width / large.height - a4.width / a4.height) < 1e-6)
    }
}
