import AVeryPersonalPainterCore
import AppKit
import CoreGraphics
import SwiftUI

/// AppKit-backed interactive `512×512` ceramic mixing tray supporting genuine stylus pressure
/// (`NSEvent.pressure`), mouse mixing, and right/Option-click sampling in `[0.0, 512.0]` pixel space.
@MainActor
final class MixingTrayNSView: NSView {
    private let model: StudioModel
    private var currentImage: CGImage?
    private var lastTrayPoint: CGPoint?
    private var isStroking: Bool = false

    init(model: StudioModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func updateImage(_ image: CGImage?) {
        currentImage = image
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Glazed ceramic porcelain base
        let porcelain = NSColor(displayP3Red: 0.968, green: 0.964, blue: 0.952, alpha: 1.0)
        ctx.setFillColor(porcelain.cgColor)
        ctx.fill(bounds)

        if let image = currentImage {
            ctx.saveGState()
            ctx.interpolationQuality = .high
            // `isFlipped == true` flips the coordinate space; undo Y flip so row 0 renders at top.
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: bounds)
            ctx.restoreGState()
        }

        // Subtle glazed ceramic inner rim highlight
        let rimRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let rimPath = CGPath(roundedRect: rimRect, cornerWidth: 11.5, cornerHeight: 11.5, transform: nil)
        ctx.addPath(rimPath)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.10).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
    }

    private func trayPoint(from event: NSEvent) -> CGPoint {
        let pt = convert(event.locationInWindow, from: nil)
        let w = max(bounds.width, 1.0)
        let h = max(bounds.height, 1.0)
        let tx = min(max(pt.x / w, 0.0), 1.0) * 512.0
        let ty = min(max(pt.y / h, 0.0), 1.0) * 512.0
        return CGPoint(x: tx, y: ty)
    }

    private func resolvedPressure(from event: NSEvent) -> Float {
        if event.subtype == .tabletPoint {
            return min(max(event.pressure, 0.08), 1.0)
        }
        return 0.68
    }

    override func mouseDown(with event: NSEvent) {
        let pt = trayPoint(from: event)
        if event.modifierFlags.contains(.option) {
            model.sampleMixingTrayOnly(x: Float(pt.x), y: Float(pt.y))
            isStroking = false
            lastTrayPoint = nil
            return
        }

        isStroking = true
        lastTrayPoint = pt
        model.strokeMixingTray(
            x: Float(pt.x),
            y: Float(pt.y),
            prevX: Float(pt.x),
            prevY: Float(pt.y),
            pressure: resolvedPressure(from: event),
            isStart: true
        )
        updateImage(model.mixingTrayImage)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isStroking else { return }
        let pt = trayPoint(from: event)
        let prev = lastTrayPoint ?? pt
        lastTrayPoint = pt
        model.strokeMixingTray(
            x: Float(pt.x),
            y: Float(pt.y),
            prevX: Float(prev.x),
            prevY: Float(prev.y),
            pressure: resolvedPressure(from: event),
            isStart: false
        )
        updateImage(model.mixingTrayImage)
    }

    override func mouseUp(with event: NSEvent) {
        isStroking = false
        lastTrayPoint = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        let pt = trayPoint(from: event)
        model.sampleMixingTrayOnly(x: Float(pt.x), y: Float(pt.y))
    }
}

struct MixingTrayCanvasView: NSViewRepresentable {
    let model: StudioModel
    let image: CGImage?
    let revision: Int

    func makeNSView(context: Context) -> MixingTrayNSView {
        let view = MixingTrayNSView(model: model)
        view.updateImage(image)
        return view
    }

    func updateNSView(_ nsView: MixingTrayNSView, context: Context) {
        _ = revision
        nsView.updateImage(image)
    }
}
