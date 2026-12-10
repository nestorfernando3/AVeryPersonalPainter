import AVeryPersonalPainterCore
import AppKit
import CoreGraphics
import SwiftUI

/// AppKit-backed interactive `512×512` sculpted porcelain mixing tray rendered at a true 1:1 square
/// aspect ratio (`336×336 pt`). Supports genuine stylus pressure (`NSEvent.pressure`), all 4
/// interactive tray modes (`Mezclar`, `Agua`, `Esponja`, `Muestrear`), live hover cursor rings via
/// `NSTrackingArea`, and right-click / Option-click instant sampling in any mode.
@MainActor
final class MixingTrayNSView: NSView {
    private let model: StudioModel
    private var currentImage: CGImage?
    private var activeMode: MixingTrayModeChoice = .mixBrush
    private var activeTint: NSColor = NSColor(displayP3Red: 0.14, green: 0.24, blue: 0.65, alpha: 1.0)
    private var isCleanWater: Bool = false

    private var lastTrayPoint: CGPoint?
    private var isStroking: Bool = false
    private var hoverTrackingArea: NSTrackingArea?
    private var isPointerInside: Bool = false
    private var hoverPointView: CGPoint = .zero

    init(model: StudioModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func updateState(
        image: CGImage?,
        mode: MixingTrayModeChoice,
        tint: NSColor,
        isCleanWater: Bool
    ) {
        self.currentImage = image
        self.activeMode = mode
        self.activeTint = tint
        self.isCleanWater = isCleanWater
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    // MARK: - Porcelain Surface & Live Mode Cursor Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Warm glazed porcelain base
        let porcelain = NSColor(displayP3Red: 0.976, green: 0.972, blue: 0.960, alpha: 1.0)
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

        // Glazed ceramic inner highlight & subtle bevel rim
        let rimRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let rimPath = CGPath(roundedRect: rimRect, cornerWidth: 12.5, cornerHeight: 12.5, transform: nil)
        ctx.addPath(rimPath)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.11).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        let innerHighlight = bounds.insetBy(dx: 1.5, dy: 1.5)
        let highlightPath = CGPath(roundedRect: innerHighlight, cornerWidth: 11.5, cornerHeight: 11.5, transform: nil)
        ctx.addPath(highlightPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.60).cgColor)
        ctx.setLineWidth(0.8)
        ctx.strokePath()

        if isPointerInside {
            drawHoverCursor(in: ctx, at: hoverPointView)
        }
    }

    private func drawHoverCursor(in ctx: CGContext, at point: CGPoint) {
        ctx.saveGState()
        ctx.setShouldAntialias(true)

        switch activeMode {
        case .mixBrush:
            let radius: CGFloat = isStroking ? 14.5 : 12.5
            let ringRect = CGRect(
                x: point.x - radius,
                y: point.y - radius,
                width: radius * 2.0,
                height: radius * 2.0
            )
            // Soft contrast halo
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.28).cgColor)
            ctx.setLineWidth(2.6)
            ctx.strokeEllipse(in: ringRect)

            // Active pigment or aqua ring
            let ringColor = isCleanWater
                ? NSColor(displayP3Red: 0.16, green: 0.58, blue: 0.89, alpha: 0.95)
                : activeTint.withAlphaComponent(0.95)
            ctx.setStrokeColor(ringColor.cgColor)
            ctx.setLineWidth(1.6)
            ctx.strokeEllipse(in: ringRect)

            // Subtle pigment center pip
            let pipRect = CGRect(x: point.x - 2.2, y: point.y - 2.2, width: 4.4, height: 4.4)
            ctx.setFillColor(ringColor.withAlphaComponent(0.75).cgColor)
            ctx.fillEllipse(in: pipRect)

        case .waterDropper:
            let outerRadius: CGFloat = isStroking ? 15.5 : 13.5
            let outerRect = CGRect(
                x: point.x - outerRadius,
                y: point.y - outerRadius,
                width: outerRadius * 2.0,
                height: outerRadius * 2.0
            )
            let aqua = NSColor(displayP3Red: 0.14, green: 0.60, blue: 0.94, alpha: 0.96)
            let aquaLight = NSColor(displayP3Red: 0.45, green: 0.82, blue: 0.99, alpha: 0.85)

            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.80).cgColor)
            ctx.setLineWidth(2.8)
            ctx.strokeEllipse(in: outerRect)

            ctx.setStrokeColor(aqua.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: outerRect)

            // Concentric water ripple ring
            let innerRadius: CGFloat = 7.0
            let innerRect = CGRect(
                x: point.x - innerRadius,
                y: point.y - innerRadius,
                width: innerRadius * 2.0,
                height: innerRadius * 2.0
            )
            ctx.setStrokeColor(aquaLight.cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: innerRect)

        case .cleanWipe:
            let radius: CGFloat = isStroking ? 16.5 : 14.5
            let ringRect = CGRect(
                x: point.x - radius,
                y: point.y - radius,
                width: radius * 2.0,
                height: radius * 2.0
            )
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(2.6)
            ctx.strokeEllipse(in: ringRect)

            ctx.setLineDash(phase: 0, lengths: [4.0, 3.0])
            ctx.setStrokeColor(NSColor(displayP3Red: 0.52, green: 0.44, blue: 0.34, alpha: 0.95).cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: ringRect)

        case .sampleOnly:
            let radius: CGFloat = 10.5
            let ringRect = CGRect(
                x: point.x - radius,
                y: point.y - radius,
                width: radius * 2.0,
                height: radius * 2.0
            )
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.90).cgColor)
            ctx.setLineWidth(2.6)
            ctx.strokeEllipse(in: ringRect)

            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: ringRect)

            // Precision loupe crosshairs
            let innerGap: CGFloat = 4.0
            let outerTick: CGFloat = 15.0
            ctx.beginPath()
            ctx.move(to: CGPoint(x: point.x - outerTick, y: point.y))
            ctx.addLine(to: CGPoint(x: point.x - innerGap, y: point.y))
            ctx.move(to: CGPoint(x: point.x + innerGap, y: point.y))
            ctx.addLine(to: CGPoint(x: point.x + outerTick, y: point.y))
            ctx.move(to: CGPoint(x: point.x, y: point.y - outerTick))
            ctx.addLine(to: CGPoint(x: point.x, y: point.y - innerGap))
            ctx.move(to: CGPoint(x: point.x, y: point.y + innerGap))
            ctx.addLine(to: CGPoint(x: point.x, y: point.y + outerTick))
            ctx.strokePath()

            let dotRect = CGRect(x: point.x - 1.5, y: point.y - 1.5, width: 3.0, height: 3.0)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.85).cgColor)
            ctx.fillEllipse(in: dotRect)
        }

        ctx.restoreGState()
    }

    // MARK: - Pointer & Tablet Handling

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

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
        hoverPointView = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        isPointerInside = true
        hoverPointView = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        isPointerInside = true
        hoverPointView = convert(event.locationInWindow, from: nil)
        let pt = trayPoint(from: event)

        if event.modifierFlags.contains(.option) {
            model.sampleMixingTrayOnly(x: Float(pt.x), y: Float(pt.y))
            isStroking = false
            lastTrayPoint = nil
            needsDisplay = true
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
            isStart: true,
            mode: model.mixingTrayMode
        )
        currentImage = model.mixingTrayImage
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        isPointerInside = true
        hoverPointView = convert(event.locationInWindow, from: nil)
        guard isStroking else {
            needsDisplay = true
            return
        }

        let pt = trayPoint(from: event)
        let prev = lastTrayPoint ?? pt
        lastTrayPoint = pt
        model.strokeMixingTray(
            x: Float(pt.x),
            y: Float(pt.y),
            prevX: Float(prev.x),
            prevY: Float(prev.y),
            pressure: resolvedPressure(from: event),
            isStart: false,
            mode: model.mixingTrayMode
        )
        currentImage = model.mixingTrayImage
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        isStroking = false
        lastTrayPoint = nil
        hoverPointView = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        isPointerInside = true
        hoverPointView = convert(event.locationInWindow, from: nil)
        let pt = trayPoint(from: event)
        model.sampleMixingTrayOnly(x: Float(pt.x), y: Float(pt.y))
        needsDisplay = true
    }
}

struct MixingTrayCanvasView: NSViewRepresentable {
    let model: StudioModel
    let image: CGImage?
    let revision: Int
    let mode: MixingTrayModeChoice
    let activeColor: Color
    let isCleanWater: Bool

    func makeNSView(context: Context) -> MixingTrayNSView {
        let view = MixingTrayNSView(model: model)
        view.updateState(
            image: image,
            mode: mode,
            tint: NSColor(activeColor),
            isCleanWater: isCleanWater
        )
        return view
    }

    func updateNSView(_ nsView: MixingTrayNSView, context: Context) {
        _ = revision
        nsView.updateState(
            image: image,
            mode: mode,
            tint: NSColor(activeColor),
            isCleanWater: isCleanWater
        )
    }
}
