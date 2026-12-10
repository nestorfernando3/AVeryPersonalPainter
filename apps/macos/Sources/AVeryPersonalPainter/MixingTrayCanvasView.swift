import AVeryPersonalPainterCore
import AppKit
import CoreGraphics
import SwiftUI

/// AppKit-backed interactive Retina (`672×672`) sculpted porcelain mixing tray rendered at a true
/// 1:1 square aspect ratio (`336×336 pt`). Supports genuine stylus pressure (`NSEvent.pressure`),
/// all 4 interactive tray modes (`Mezclar`, `Agua`, `Esponja`, `Muestrear`), live hover cursor rings
/// synchronized to `engine_mixing_tray_brush_radius_norm`, direct drag-and-drop pigment pan deposits
/// (`"avpp-pigment:<slot>"`), and right-click / Option-click instant sampling in any mode.
@MainActor
final class MixingTrayNSView: NSView {
    private static let pigmentDragPrefix = "avpp-pigment:"

    private let model: StudioModel
    private var currentImage: CGImage?
    private var activeMode: MixingTrayModeChoice = .mixBrush
    private var activeTint: NSColor = NSColor(displayP3Red: 0.14, green: 0.24, blue: 0.65, alpha: 1.0)
    private var isCleanWater: Bool = false

    private var lastTrayPoint: CGPoint?
    private var isStroking: Bool = false
    private var lastPressure: Float = 0.68
    private var hoverTrackingArea: NSTrackingArea?
    private var isPointerInside: Bool = false
    private var hoverPointView: CGPoint = .zero

    private var isDropTargeted: Bool = false
    private var dropHoverPointView: CGPoint = .zero
    private var dropPreviewColor: NSColor?

    init(model: StudioModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.masksToBounds = true
        registerForDraggedTypes([
            .string,
            NSPasteboard.PasteboardType("public.utf8-plain-text"),
        ])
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

    // MARK: - Drag-and-Drop Pan-to-Well Pigment Deposit

    private func parseDraggedPigmentSlot(from info: NSDraggingInfo) -> Int? {
        let pb = info.draggingPasteboard
        let raw = pb.string(forType: .string)
            ?? pb.string(forType: NSPasteboard.PasteboardType("public.utf8-plain-text"))
        guard let raw, raw.hasPrefix(Self.pigmentDragPrefix) else { return nil }
        let suffix = raw.dropFirst(Self.pigmentDragPrefix.count)
        guard let slot = Int(suffix), slot >= 0, slot < PigmentRecipeModel.slotCount else { return nil }
        return slot
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let slot = parseDraggedPigmentSlot(from: sender) else {
            return []
        }
        isDropTargeted = true
        dropHoverPointView = convert(sender.draggingLocation, from: nil)
        if let meta = model.pigmentMetadata(forSlot: slot) {
            dropPreviewColor = NSColor(
                displayP3Red: CGFloat(meta.previewR),
                green: CGFloat(meta.previewG),
                blue: CGFloat(meta.previewB),
                alpha: 1.0
            )
        } else {
            dropPreviewColor = activeTint
        }
        needsDisplay = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard parseDraggedPigmentSlot(from: sender) != nil else {
            return []
        }
        isDropTargeted = true
        dropHoverPointView = convert(sender.draggingLocation, from: nil)
        needsDisplay = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropTargeted = false
        dropPreviewColor = nil
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer {
            isDropTargeted = false
            dropPreviewColor = nil
            needsDisplay = true
        }
        guard let slot = parseDraggedPigmentSlot(from: sender) else { return false }
        let ptView = convert(sender.draggingLocation, from: nil)
        let logical = trayPoint(fromViewPoint: ptView)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        model.depositPigmentOnTray(slot: slot, x: Float(logical.x), y: Float(logical.y))
        currentImage = model.mixingTrayImage
        return true
    }

    // MARK: - Porcelain Surface & Live Mode Cursor Drawing

    private func syncedCursorRadius(for mode: MixingTrayModeChoice) -> CGFloat {
        let effectivePressure: Float = isStroking ? lastPressure : 0.68
        let norm = EngineBridge.mixingTrayBrushRadiusNorm(pressure: effectivePressure, mode: mode)
        let baseWidth = max(bounds.width, 1.0)
        return min(max(CGFloat(norm) * baseWidth, 6.0), baseWidth * 0.28)
    }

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
        ctx.setStrokeColor(
            isDropTargeted
                ? NSColor.controlAccentColor.withAlphaComponent(0.82).cgColor
                : NSColor.black.withAlphaComponent(0.11).cgColor
        )
        ctx.setLineWidth(isDropTargeted ? 2.2 : 1.0)
        ctx.strokePath()

        let innerHighlight = bounds.insetBy(dx: 1.5, dy: 1.5)
        let highlightPath = CGPath(roundedRect: innerHighlight, cornerWidth: 11.5, cornerHeight: 11.5, transform: nil)
        ctx.addPath(highlightPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.60).cgColor)
        ctx.setLineWidth(0.8)
        ctx.strokePath()

        if isDropTargeted {
            drawDropPreview(in: ctx, at: dropHoverPointView)
        } else if isPointerInside {
            drawHoverCursor(in: ctx, at: hoverPointView)
        }
    }

    private func drawDropPreview(in ctx: CGContext, at point: CGPoint) {
        ctx.saveGState()
        ctx.setShouldAntialias(true)
        let radius = syncedCursorRadius(for: .mixBrush)
        let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        let tint = (dropPreviewColor ?? activeTint)

        ctx.setFillColor(tint.withAlphaComponent(0.28).cgColor)
        ctx.fillEllipse(in: rect)

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.90).cgColor)
        ctx.setLineWidth(2.6)
        ctx.strokeEllipse(in: rect)

        ctx.setStrokeColor(tint.withAlphaComponent(0.96).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: rect)
        ctx.restoreGState()
    }

    private func drawHoverCursor(in ctx: CGContext, at point: CGPoint) {
        ctx.saveGState()
        ctx.setShouldAntialias(true)
        let radius = syncedCursorRadius(for: activeMode)

        switch activeMode {
        case .mixBrush:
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
            let outerRect = CGRect(
                x: point.x - radius,
                y: point.y - radius,
                width: radius * 2.0,
                height: radius * 2.0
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
            let innerRadius = max(radius * 0.52, 4.5)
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
            let innerGap: CGFloat = 3.5
            let outerTick: CGFloat = radius + 4.5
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

    private func trayPoint(fromViewPoint pt: CGPoint) -> CGPoint {
        let w = max(bounds.width, 1.0)
        let h = max(bounds.height, 1.0)
        let tx = min(max(pt.x / w, 0.0), 1.0) * 512.0
        let ty = min(max(pt.y / h, 0.0), 1.0) * 512.0
        return CGPoint(x: tx, y: ty)
    }

    private func trayPoint(from event: NSEvent) -> CGPoint {
        trayPoint(fromViewPoint: convert(event.locationInWindow, from: nil))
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
        lastPressure = resolvedPressure(from: event)
        model.strokeMixingTray(
            x: Float(pt.x),
            y: Float(pt.y),
            prevX: Float(pt.x),
            prevY: Float(pt.y),
            pressure: lastPressure,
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
        lastPressure = resolvedPressure(from: event)
        model.strokeMixingTray(
            x: Float(pt.x),
            y: Float(pt.y),
            prevX: Float(prev.x),
            prevY: Float(prev.y),
            pressure: lastPressure,
            isStart: false,
            mode: model.mixingTrayMode
        )
        currentImage = model.mixingTrayImage
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        isStroking = false
        lastTrayPoint = nil
        lastPressure = 0.68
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
