import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AVeryPersonalPainterCore

@Suite("Selection, Image Import & Sheet Size", .serialized)
@MainActor
struct RegionSelectionTests {
    private let canvas = CGSize(width: 2048, height: 2048)

    @Test("Moves and flips land on whole pixels, and flipping mirrors what is on screen")
    func transforms() {
        var t = SelectionTransform()
        t.translation = CGSize(width: 10.4, height: -3.6)
        let move = t.affine(around: CGPoint(x: 50.5, y: 20))
        #expect(move == CGAffineTransform(translationX: 10, y: -4))

        let center = CGPoint(x: 100, y: 100)
        var turned = SelectionTransform()
        turned.rotation = 0.6
        turned.scale = 1.5
        let before = CGPoint(x: 130, y: 90).applying(turned.affine(around: center))
        turned.flip()
        let after = CGPoint(x: 130, y: 90).applying(turned.affine(around: center))
        #expect(abs((before.x - 100) + (after.x - 100)) < 1e-9)
        #expect(abs(before.y - after.y) < 1e-9)
    }

    @Test("Outlines are clipped to the sheet and accidental clicks select nothing")
    func outlines() {
        let selection = RegionSelection()
        selection.shape = .rectangle
        selection.beginOutline(at: CGPoint(x: 100, y: 100))
        selection.extendOutline(to: CGPoint(x: -50, y: 300))
        selection.finishOutline(canvas: canvas)
        #expect(selection.bounds == CGRect(x: 0, y: 100, width: 100, height: 200))
        #expect(selection.contains(CGPoint(x: 50, y: 200)))
        #expect(!selection.contains(CGPoint(x: 150, y: 200)))

        selection.beginOutline(at: CGPoint(x: 500, y: 500))
        selection.extendOutline(to: CGPoint(x: 501, y: 501))
        selection.finishOutline(canvas: canvas)
        #expect(!selection.hasOutline)

        selection.shape = .lasso
        selection.beginOutline(at: CGPoint(x: 10, y: 10))
        for point in [CGPoint(x: 90, y: 10), CGPoint(x: 90, y: 90)] { selection.extendOutline(to: point) }
        selection.finishOutline(canvas: canvas)
        #expect(selection.contains(CGPoint(x: 80, y: 30)))
        #expect(!selection.contains(CGPoint(x: 20, y: 80)))
    }

    @Test("Crop frames use whole tiles, stay on the sheet and keep the minimum side")
    func cropFrames() {
        #expect(RegionSelection.cropFrame(for: CGRect(x: 70, y: 130, width: 900, height: 600), canvas: canvas)
            == CGRect(x: 64, y: 128, width: 960, height: 640))
        let small = RegionSelection.cropFrame(for: CGRect(x: 2000, y: 1000, width: 40, height: 40), canvas: canvas)
        #expect(small == CGRect(x: 1536, y: 768, width: 512, height: 512))
    }

    private func samplePNG(width: Int, height: Int) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(colorSpace: space, components: [0.8, 0.4, 0.2, 0.5])!)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test("Images are decoded in Display P3 with straight alpha and bounded size")
    func decoding() throws {
        let image = try #require(ImportedImage.decode(.data(try samplePNG(width: 400, height: 100)), maxSide: 200))
        #expect((image.width, image.height) == (200, 50))
        let pixel = Array(image.rgba[(25 * 200 + 100) * 4..<(25 * 200 + 100) * 4 + 4]).map(Int.init)
        for (value, expected) in zip(pixel, [204, 102, 51, 128]) { #expect(abs(value - expected) <= 2) }
        #expect(image.placement(in: canvas) == CGRect(x: 0, y: 768, width: 2048, height: 512))
        #expect(ImportedImage.decode(.data(Data([1, 2, 3])), maxSide: 200) == nil)
    }

    @Test("Import, repeated adjustments, duplicate, erase, undo and crop through the real engine")
    func engineRoundTrip() async throws {
        let bridge = EngineBridge()
        if case .failure(let error) = await bridge.attachHeadlessAsync(canvasPreset: .preset2K) { throw error }
        let model = StudioModel(engineBridge: bridge)
        model.refreshLayersFromEngine()
        let selection = model.regionSelection
        #expect(await model.importImage(from: .data(try samplePNG(width: 200, height: 100)), name: "Foto"))
        #expect(model.layers.count == 2)
        #expect(selection.bounds == CGRect(x: 0, y: 512, width: 2048, height: 1024))
        let imported = bridge.pollTelemetry().undoSteps

        // Several adjustments stay one undo step.
        selection.transform.scale = 0.5
        await model.applySelectionTransform()
        selection.transform.translation = CGSize(width: 200, height: 100)
        await model.applySelectionTransform()
        await model.flipSelection()
        #expect(bridge.pollTelemetry().undoSteps == imported + 1)

        await model.duplicateSelection()
        #expect(bridge.pollTelemetry().undoSteps == imported + 2)
        model.undo()
        #expect(bridge.pollTelemetry().undoSteps == imported + 1)
        #expect(selection.transform == SelectionTransform())
        await model.eraseSelection()
        #expect(bridge.pollTelemetry().undoSteps == imported + 2)
        #expect(!selection.hasOutline)

        // Nothing left to change on this layer.
        model.selectWholeSheet()
        selection.transform.translation = CGSize(width: 64, height: 0)
        await model.applySelectionTransform()
        #expect(bridge.pollTelemetry().undoSteps == imported + 2)
        #expect(selection.transform == SelectionTransform())

        #expect(await model.cropSheet(to: CGRect(x: 512, y: 0, width: 1024, height: 768)))
        #expect(model.activeCanvasSize == CGSize(width: 1024, height: 768))
        #expect(!selection.isActive)
        #expect(model.hasUnsavedChanges)
        #expect(!(await model.cropSheet(to: CGRect(x: 0, y: 0, width: 100, height: 100))))
    }
}
