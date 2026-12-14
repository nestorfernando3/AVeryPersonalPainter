import AVeryPersonalPainterCore
import AppKit
import CoreGraphics
import QuartzCore
import SwiftUI

/// AppKit-backed interactive Retina (`672×672`) sculpted porcelain mixing tray rendered at a true
/// 1:1 square aspect ratio (`336×336 pt`). Supports genuine stylus pressure (`NSEvent.pressure`),
/// 60 Hz display-refresh coalescing for 240 Hz stylus drags with guaranteed final crisp refresh and
/// undo commit on release, all 4 interactive tray modes (`Mezclar`, `Agua`, `Esponja`, `Muestrear`),
/// live hover cursor rings synchronized to `engine_mixing_tray_brush_radius_norm`, SDF-snapped
/// pan-to-well drag-and-drop previews (`"avpp-pigment:<slot>"`), and right-click / Option-click sampling.
@MainActor
final class MixingTrayNSView: NSView {
    private static let pigmentDragPrefix = "avpp-pigment:"
    private static let minRefreshInterval: CFTimeInterval = 1.0 / 60.0

    /// Exact analytic UV well geometry mirroring `well_sdf` in `mixing_tray.wgsl` and `WELL_SPECS_UV`
    /// in `crates/engine-media/src/mixing_tray.rs` (`0..3` upper porcelain cups + `4` lower wash terrace).
    private struct WellGeometryUV {
        let cx: CGFloat
        let cy: CGFloat
        let hx: CGFloat
        let hy: CGFloat
        let cornerR: CGFloat
    }

    private static let wellSpecsUV: [WellGeometryUV] = [
        WellGeometryUV(cx: 0.1425, cy: 0.25, hx: 0.1025, hy: 0.20, cornerR: 0.042),
        WellGeometryUV(cx: 0.3725, cy: 0.25, hx: 0.1025, hy: 0.20, cornerR: 0.042),
        WellGeometryUV(cx: 0.6275, cy: 0.25, hx: 0.1025, hy: 0.20, cornerR: 0.042),
        WellGeometryUV(cx: 0.8575, cy: 0.25, hx: 0.1025, hy: 0.20, cornerR: 0.042),
        WellGeometryUV(cx: 0.5000, cy: 0.73, hx: 0.4600, hy: 0.22, cornerR: 0.048),
    ]

    private let model: StudioModel
    private var currentImage: CGImage?
    private var activeMode: MixingTrayModeChoice = .mixBrush
    private var activeTint: NSColor = NSColor(displayP3Red: 0.14, green: 0.24, blue: 0.65, alpha: 1.0)
    private var isCleanWater: Bool = false

    private var lastTrayPoint: CGPoint?
    private var isStroking: Bool = false
    private var activeStrokeMode: MixingTrayModeChoice = .mixBrush
    private var lastPressure: Float = 0.68
    private var lastRefreshTimestamp: CFTimeInterval = 0
    private var strokeGeneration: UInt64 = 0
    private var pendingCoalescedRefresh: Bool = false
    private var hasUnflushedStrokeSinceRefresh: Bool = false

    private var hoverTrackingArea: NSTrackingArea?
    private var isPointerInside: Bool = false
    private var hoverPointView: CGPoint = .zero

    private var isDropTargeted: Bool = false
    private var dropHoverPointView: CGPoint = .zero
    private var snappedDropPointView: CGPoint = .zero
    private var snappedDropWellID: UInt32 = 255
    private var dropPreviewColor: NSColor?

    // 100% GPU-composited CoreAnimation sublayers (eliminates 240 Hz software CGContext redraws
    // of the 672×672 porcelain CGImage on hover/drag!).
    private let porcelainImageLayer = CALayer()
    private let innerHighlightLayer = CAShapeLayer()
    private let outerRimLayer = CAShapeLayer()

    private let dropOverlayLayer = CALayer()
    private let dropWellFillLayer = CAShapeLayer()
    private let dropWellWhiteStrokeLayer = CAShapeLayer()
    private let dropWellTintStrokeLayer = CAShapeLayer()
    private let dropTetherLayer = CAShapeLayer()
    private let dropHaloLayer = CAShapeLayer()
    private let dropFillLayer = CAShapeLayer()
    private let dropWhiteRingLayer = CAShapeLayer()
    private let dropTintRingLayer = CAShapeLayer()
    private let dropPipLayer = CAShapeLayer()

    private let cursorContainerLayer = CALayer()
    private let cursorOuterHaloLayer = CAShapeLayer()
    private let cursorMainRingLayer = CAShapeLayer()
    private let cursorDetailLayer = CAShapeLayer()
    private let cursorCenterDotLayer = CAShapeLayer()

    private var cachedLayoutSize: CGSize = .zero
    private var cachedCursorMode: MixingTrayModeChoice?
    private var cachedCursorRadiusQ: Int = -1
    private var cachedCursorTintSignature: UInt64 = 0
    private var cachedCursorCleanWater: Bool = false
    private var cachedDropWellID: UInt32 = 255
    private var cachedDropBounds: CGSize = .zero

    init(model: StudioModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setupCompositedLayers()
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

    // MARK: - VoiceOver Accessibility

    override func isAccessibilityElement() -> Bool {
        true
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .image
    }

    override func accessibilityRoleDescription() -> String? {
        StudioL10n.string("Mesa de mezcla de porcelana")
    }

    override func accessibilityLabel() -> String? {
        StudioL10n.string("Mesa de mezcla de porcelana")
    }

    override func accessibilityValue() -> Any? {
        StudioL10n.string("Modo \(activeMode.label). Receta activa: \(model.activeRecipeTitle)")
    }

    override func accessibilityHelp() -> String? {
        activeMode.hintText
    }

    private func setupCompositedLayers() {
        guard let root = layer else { return }
        root.backgroundColor = NSColor(displayP3Red: 0.976, green: 0.972, blue: 0.960, alpha: 1.0).cgColor
        root.cornerRadius = 13
        root.masksToBounds = true

        porcelainImageLayer.contentsGravity = .resize
        porcelainImageLayer.minificationFilter = .trilinear
        porcelainImageLayer.magnificationFilter = .linear
        porcelainImageLayer.actions = Self.disabledLayerActions
        root.addSublayer(porcelainImageLayer)

        innerHighlightLayer.fillColor = nil
        innerHighlightLayer.strokeColor = NSColor.white.withAlphaComponent(0.60).cgColor
        innerHighlightLayer.lineWidth = 0.8
        innerHighlightLayer.actions = Self.disabledLayerActions
        root.addSublayer(innerHighlightLayer)

        outerRimLayer.fillColor = nil
        outerRimLayer.strokeColor = NSColor.black.withAlphaComponent(0.11).cgColor
        outerRimLayer.lineWidth = 1.0
        outerRimLayer.actions = Self.disabledLayerActions
        root.addSublayer(outerRimLayer)

        dropOverlayLayer.isHidden = true
        dropOverlayLayer.actions = Self.disabledLayerActions
        for shape in [
            dropWellFillLayer,
            dropWellWhiteStrokeLayer,
            dropWellTintStrokeLayer,
            dropTetherLayer,
            dropHaloLayer,
            dropFillLayer,
            dropWhiteRingLayer,
            dropTintRingLayer,
            dropPipLayer,
        ] {
            shape.actions = Self.disabledLayerActions
            dropOverlayLayer.addSublayer(shape)
        }
        dropWellWhiteStrokeLayer.fillColor = nil
        dropWellWhiteStrokeLayer.strokeColor = NSColor.white.withAlphaComponent(0.86).cgColor
        dropWellWhiteStrokeLayer.lineWidth = 3.0

        dropWellTintStrokeLayer.fillColor = nil
        dropWellTintStrokeLayer.lineWidth = 1.45

        dropTetherLayer.fillColor = nil
        dropTetherLayer.lineWidth = 1.1
        dropTetherLayer.lineDashPattern = [3.0, 2.5]

        dropWhiteRingLayer.fillColor = nil
        dropWhiteRingLayer.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        dropWhiteRingLayer.lineWidth = 2.6

        dropTintRingLayer.fillColor = nil
        dropTintRingLayer.lineWidth = 1.55

        dropPipLayer.fillColor = NSColor.white.withAlphaComponent(0.82).cgColor
        root.addSublayer(dropOverlayLayer)

        cursorContainerLayer.isHidden = true
        cursorContainerLayer.bounds = .zero
        cursorContainerLayer.actions = Self.disabledLayerActions
        for shape in [
            cursorOuterHaloLayer,
            cursorMainRingLayer,
            cursorDetailLayer,
            cursorCenterDotLayer,
        ] {
            shape.actions = Self.disabledLayerActions
            cursorContainerLayer.addSublayer(shape)
        }
        root.addSublayer(cursorContainerLayer)
        applyBackingScale(NSScreen.main?.backingScaleFactor ?? 2.0)
    }

    private static let disabledLayerActions: [String: CAAction] = [
        "position": NSNull(),
        "bounds": NSNull(),
        "frame": NSNull(),
        "path": NSNull(),
        "contents": NSNull(),
        "hidden": NSNull(),
        "strokeColor": NSNull(),
        "fillColor": NSNull(),
        "lineWidth": NSNull(),
        "lineDashPattern": NSNull(),
    ]

    private func applyBackingScale(_ scale: CGFloat) {
        let s = max(scale, 1.0)
        porcelainImageLayer.contentsScale = s
        for shape in [
            innerHighlightLayer,
            outerRimLayer,
            dropWellFillLayer,
            dropWellWhiteStrokeLayer,
            dropWellTintStrokeLayer,
            dropTetherLayer,
            dropHaloLayer,
            dropFillLayer,
            dropWhiteRingLayer,
            dropTintRingLayer,
            dropPipLayer,
            cursorOuterHaloLayer,
            cursorMainRingLayer,
            cursorDetailLayer,
            cursorCenterDotLayer,
        ] {
            shape.contentsScale = s
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let scale = window?.backingScaleFactor {
            applyBackingScale(scale)
        }
    }

    override func layout() {
        super.layout()
        guard bounds.size != cachedLayoutSize else { return }
        cachedLayoutSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        porcelainImageLayer.frame = bounds
        dropOverlayLayer.frame = bounds

        let rimRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        outerRimLayer.frame = bounds
        outerRimLayer.path = CGPath(
            roundedRect: rimRect,
            cornerWidth: 12.5,
            cornerHeight: 12.5,
            transform: nil
        )

        let innerHighlight = bounds.insetBy(dx: 1.5, dy: 1.5)
        innerHighlightLayer.frame = bounds
        innerHighlightLayer.path = CGPath(
            roundedRect: innerHighlight,
            cornerWidth: 11.5,
            cornerHeight: 11.5,
            transform: nil
        )
        CATransaction.commit()

        if isDropTargeted {
            updateDropOverlayLayers()
        } else if isPointerInside {
            updateHoverCursorLayers(forceRebuild: true)
        }
    }

    private func syncPorcelainContents(_ image: CGImage?) {
        if currentImage !== image {
            currentImage = image
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            porcelainImageLayer.contents = image
            CATransaction.commit()
        }
    }

    func updateState(
        image: CGImage?,
        mode: MixingTrayModeChoice,
        tint: NSColor,
        isCleanWater: Bool
    ) {
        syncPorcelainContents(image)
        self.activeMode = mode
        self.activeTint = tint
        self.isCleanWater = isCleanWater
        if isDropTargeted {
            updateDropOverlayLayers()
        } else if isPointerInside {
            updateHoverCursorLayers(forceRebuild: false)
        }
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

    private func updateSnappedDropTarget(forViewPoint ptView: CGPoint) {
        dropHoverPointView = ptView
        let logical = trayPoint(fromViewPoint: ptView)
        let snapped = model.snapMixingTrayPoint(x: Float(logical.x), y: Float(logical.y))
        snappedDropWellID = snapped.wellID
        snappedDropPointView = viewPoint(
            fromTrayPoint: CGPoint(x: CGFloat(snapped.x), y: CGFloat(snapped.y))
        )
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let slot = parseDraggedPigmentSlot(from: sender) else {
            return []
        }
        isDropTargeted = true
        updateSnappedDropTarget(forViewPoint: convert(sender.draggingLocation, from: nil))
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
        updateRimAndOverlayVisibility()
        updateDropOverlayLayers()
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard parseDraggedPigmentSlot(from: sender) != nil else {
            return []
        }
        isDropTargeted = true
        updateSnappedDropTarget(forViewPoint: convert(sender.draggingLocation, from: nil))
        updateRimAndOverlayVisibility()
        updateDropOverlayLayers()
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropTargeted = false
        snappedDropWellID = 255
        dropPreviewColor = nil
        updateRimAndOverlayVisibility()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer {
            isDropTargeted = false
            snappedDropWellID = 255
            dropPreviewColor = nil
            updateRimAndOverlayVisibility()
        }
        guard let slot = parseDraggedPigmentSlot(from: sender) else { return false }
        let ptView = convert(sender.draggingLocation, from: nil)
        let logical = trayPoint(fromViewPoint: ptView)
        let snapped = model.snapMixingTrayPoint(x: Float(logical.x), y: Float(logical.y))
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        model.depositPigmentOnTray(slot: slot, x: snapped.x, y: snapped.y)
        syncPorcelainContents(model.mixingTrayImage)
        return true
    }

    // MARK: - GPU-Composited Cursor & Drop-Preview Overlays

    private func syncedCursorRadius(for mode: MixingTrayModeChoice) -> CGFloat {
        let effectivePressure: Float = isStroking ? lastPressure : 0.68
        let norm = EngineBridge.mixingTrayBrushRadiusNorm(pressure: effectivePressure, mode: mode)
        let baseWidth = max(bounds.width, 1.0)
        return min(max(CGFloat(norm) * baseWidth, 6.0), baseWidth * 0.28)
    }

    private func updateRimAndOverlayVisibility() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outerRimLayer.strokeColor = isDropTargeted
            ? NSColor.controlAccentColor.withAlphaComponent(0.82).cgColor
            : NSColor.black.withAlphaComponent(0.11).cgColor
        outerRimLayer.lineWidth = isDropTargeted ? 2.2 : 1.0
        dropOverlayLayer.isHidden = !isDropTargeted
        cursorContainerLayer.isHidden = isDropTargeted || !isPointerInside
        CATransaction.commit()
    }

    private func wellContourPath(for wellID: UInt32) -> CGPath? {
        let idx = Int(wellID)
        guard idx >= 0, idx < Self.wellSpecsUV.count else { return nil }
        let spec = Self.wellSpecsUV[idx]
        let w = bounds.width
        let h = bounds.height
        guard w > 1, h > 1 else { return nil }

        // Inset by `0.006` UV to match the exact concave porcelain interior wall in `mixing_tray.wgsl`
        let insetUV: CGFloat = 0.006
        let innerHX = max(spec.hx - insetUV, 0.01)
        let innerHY = max(spec.hy - insetUV, 0.01)
        let rect = CGRect(
            x: (spec.cx - innerHX) * w,
            y: (spec.cy - innerHY) * h,
            width: 2.0 * innerHX * w,
            height: 2.0 * innerHY * h
        )
        let cornerRadius = max((spec.cornerR - insetUV) * min(w, h), 4.0)
        return CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    }

    private func updateDropOverlayLayers() {
        let tint = dropPreviewColor ?? activeTint
        let snappedPoint = snappedDropPointView
        let rawPoint = dropHoverPointView
        let radius = syncedCursorRadius(for: .mixBrush)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if cachedDropWellID != snappedDropWellID || cachedDropBounds != bounds.size {
            cachedDropWellID = snappedDropWellID
            cachedDropBounds = bounds.size
            let wellPath = wellContourPath(for: snappedDropWellID)
            dropWellFillLayer.path = wellPath
            dropWellWhiteStrokeLayer.path = wellPath
            dropWellTintStrokeLayer.path = wellPath
        }
        let hasWell = dropWellFillLayer.path != nil
        dropWellFillLayer.isHidden = !hasWell
        dropWellWhiteStrokeLayer.isHidden = !hasWell
        dropWellTintStrokeLayer.isHidden = !hasWell
        dropWellFillLayer.fillColor = tint.withAlphaComponent(0.075).cgColor
        dropWellTintStrokeLayer.strokeColor = tint.withAlphaComponent(0.72).cgColor

        let snapDist = hypot(rawPoint.x - snappedPoint.x, rawPoint.y - snappedPoint.y)
        if snapDist > 4.5 {
            let tether = CGMutablePath()
            tether.move(to: rawPoint)
            tether.addLine(to: snappedPoint)
            dropTetherLayer.path = tether
            dropTetherLayer.strokeColor = tint.withAlphaComponent(0.40).cgColor
            dropTetherLayer.isHidden = false
        } else {
            dropTetherLayer.isHidden = true
        }

        let haloRadius = radius * 1.24
        let haloPath = CGPath(
            ellipseIn: CGRect(
                x: snappedPoint.x - haloRadius,
                y: snappedPoint.y - haloRadius,
                width: haloRadius * 2,
                height: haloRadius * 2
            ),
            transform: nil
        )
        dropHaloLayer.path = haloPath
        dropHaloLayer.fillColor = tint.withAlphaComponent(0.13).cgColor

        let ringPath = CGPath(
            ellipseIn: CGRect(
                x: snappedPoint.x - radius,
                y: snappedPoint.y - radius,
                width: radius * 2,
                height: radius * 2
            ),
            transform: nil
        )
        dropFillLayer.path = ringPath
        dropFillLayer.fillColor = tint.withAlphaComponent(0.32).cgColor
        dropWhiteRingLayer.path = ringPath
        dropTintRingLayer.path = ringPath
        dropTintRingLayer.strokeColor = tint.withAlphaComponent(0.96).cgColor

        dropPipLayer.path = CGPath(
            ellipseIn: CGRect(x: snappedPoint.x - 2.3, y: snappedPoint.y - 2.3, width: 4.6, height: 4.6),
            transform: nil
        )

        CATransaction.commit()
    }

    private static func tintSignature(for color: NSColor) -> UInt64 {
        guard let p3 = color.usingColorSpace(.displayP3) else { return 0 }
        let r = UInt64((min(max(p3.redComponent, 0), 1) * 1023.0).rounded())
        let g = UInt64((min(max(p3.greenComponent, 0), 1) * 1023.0).rounded())
        let b = UInt64((min(max(p3.blueComponent, 0), 1) * 1023.0).rounded())
        let a = UInt64((min(max(p3.alphaComponent, 0), 1) * 255.0).rounded())
        return (r << 30) | (g << 20) | (b << 10) | a
    }

    private func updateHoverCursorLayers(forceRebuild: Bool) {
        let shouldShow = isPointerInside && !isDropTargeted
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        cursorContainerLayer.isHidden = !shouldShow
        guard shouldShow else {
            CATransaction.commit()
            return
        }

        // Fast 240 Hz hover path: only move the GPU container transform!
        cursorContainerLayer.position = hoverPointView

        let radius = syncedCursorRadius(for: activeMode)
        let radiusQ = Int((radius * 4.0).rounded())
        let tintSig = activeMode == .mixBrush ? Self.tintSignature(for: activeTint) : 0
        let cleanFlag = activeMode == .mixBrush ? isCleanWater : false

        if !forceRebuild
            && cachedCursorMode == activeMode
            && cachedCursorRadiusQ == radiusQ
            && cachedCursorTintSignature == tintSig
            && cachedCursorCleanWater == cleanFlag
        {
            CATransaction.commit()
            return
        }

        cachedCursorMode = activeMode
        cachedCursorRadiusQ = radiusQ
        cachedCursorTintSignature = tintSig
        cachedCursorCleanWater = cleanFlag

        let ringPath = CGPath(
            ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2.0, height: radius * 2.0),
            transform: nil
        )

        cursorOuterHaloLayer.fillColor = nil
        cursorMainRingLayer.fillColor = nil
        cursorMainRingLayer.lineDashPattern = nil
        cursorDetailLayer.fillColor = nil
        cursorDetailLayer.strokeColor = nil
        cursorCenterDotLayer.isHidden = true

        switch activeMode {
        case .mixBrush:
            let ringColor = isCleanWater
                ? NSColor(displayP3Red: 0.16, green: 0.58, blue: 0.89, alpha: 0.95)
                : activeTint.withAlphaComponent(0.95)

            cursorOuterHaloLayer.path = ringPath
            cursorOuterHaloLayer.strokeColor = NSColor.black.withAlphaComponent(0.28).cgColor
            cursorOuterHaloLayer.lineWidth = 2.6

            cursorMainRingLayer.path = ringPath
            cursorMainRingLayer.strokeColor = ringColor.cgColor
            cursorMainRingLayer.lineWidth = 1.6

            cursorDetailLayer.isHidden = false
            cursorDetailLayer.path = CGPath(
                ellipseIn: CGRect(x: -2.2, y: -2.2, width: 4.4, height: 4.4),
                transform: nil
            )
            cursorDetailLayer.fillColor = ringColor.withAlphaComponent(0.75).cgColor

        case .waterDropper:
            let aqua = NSColor(displayP3Red: 0.14, green: 0.60, blue: 0.94, alpha: 0.96)
            let aquaLight = NSColor(displayP3Red: 0.45, green: 0.82, blue: 0.99, alpha: 0.85)

            cursorOuterHaloLayer.path = ringPath
            cursorOuterHaloLayer.strokeColor = NSColor.white.withAlphaComponent(0.80).cgColor
            cursorOuterHaloLayer.lineWidth = 2.8

            cursorMainRingLayer.path = ringPath
            cursorMainRingLayer.strokeColor = aqua.cgColor
            cursorMainRingLayer.lineWidth = 1.5

            let innerRadius = max(radius * 0.52, 4.5)
            cursorDetailLayer.isHidden = false
            cursorDetailLayer.path = CGPath(
                ellipseIn: CGRect(
                    x: -innerRadius,
                    y: -innerRadius,
                    width: innerRadius * 2.0,
                    height: innerRadius * 2.0
                ),
                transform: nil
            )
            cursorDetailLayer.strokeColor = aquaLight.cgColor
            cursorDetailLayer.lineWidth = 1.0

        case .cleanWipe:
            cursorOuterHaloLayer.path = ringPath
            cursorOuterHaloLayer.strokeColor = NSColor.white.withAlphaComponent(0.85).cgColor
            cursorOuterHaloLayer.lineWidth = 2.6

            cursorMainRingLayer.path = ringPath
            cursorMainRingLayer.lineDashPattern = [4.0, 3.0]
            cursorMainRingLayer.strokeColor = NSColor(displayP3Red: 0.52, green: 0.44, blue: 0.34, alpha: 0.95).cgColor
            cursorMainRingLayer.lineWidth = 1.5

            cursorDetailLayer.isHidden = true

        case .sampleOnly:
            cursorOuterHaloLayer.path = ringPath
            cursorOuterHaloLayer.strokeColor = NSColor.white.withAlphaComponent(0.90).cgColor
            cursorOuterHaloLayer.lineWidth = 2.6

            cursorMainRingLayer.path = ringPath
            cursorMainRingLayer.strokeColor = NSColor.black.withAlphaComponent(0.75).cgColor
            cursorMainRingLayer.lineWidth = 1.2

            let innerGap: CGFloat = 3.5
            let outerTick: CGFloat = radius + 4.5
            let cross = CGMutablePath()
            cross.move(to: CGPoint(x: -outerTick, y: 0))
            cross.addLine(to: CGPoint(x: -innerGap, y: 0))
            cross.move(to: CGPoint(x: innerGap, y: 0))
            cross.addLine(to: CGPoint(x: outerTick, y: 0))
            cross.move(to: CGPoint(x: 0, y: -outerTick))
            cross.addLine(to: CGPoint(x: 0, y: -innerGap))
            cross.move(to: CGPoint(x: 0, y: innerGap))
            cross.addLine(to: CGPoint(x: 0, y: outerTick))
            cursorDetailLayer.isHidden = false
            cursorDetailLayer.path = cross
            cursorDetailLayer.strokeColor = NSColor.black.withAlphaComponent(0.75).cgColor
            cursorDetailLayer.lineWidth = 1.2

            cursorCenterDotLayer.isHidden = false
            cursorCenterDotLayer.path = CGPath(
                ellipseIn: CGRect(x: -1.5, y: -1.5, width: 3.0, height: 3.0),
                transform: nil
            )
            cursorCenterDotLayer.fillColor = NSColor.black.withAlphaComponent(0.85).cgColor
        }

        CATransaction.commit()
    }

    // MARK: - Pointer & Tablet Handling

    private func trayPoint(fromViewPoint pt: CGPoint) -> CGPoint {
        let w = max(bounds.width, 1.0)
        let h = max(bounds.height, 1.0)
        let tx = min(max(pt.x / w, 0.0), 1.0) * 512.0
        let ty = min(max(pt.y / h, 0.0), 1.0) * 512.0
        return CGPoint(x: tx, y: ty)
    }

    private func viewPoint(fromTrayPoint pt: CGPoint) -> CGPoint {
        let w = max(bounds.width, 1.0)
        let h = max(bounds.height, 1.0)
        return CGPoint(
            x: min(max(pt.x / 512.0, 0.0), 1.0) * w,
            y: min(max(pt.y / 512.0, 0.0), 1.0) * h
        )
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

    private func flushCoalescedTrayRefresh(syncRecipe: Bool) {
        hasUnflushedStrokeSinceRefresh = false
        lastRefreshTimestamp = CACurrentMediaTime()

        if activeStrokeMode != .sampleOnly {
            model.refreshMixingTrayImage()
            syncPorcelainContents(model.mixingTrayImage)
        }

        if syncRecipe && (activeStrokeMode == .mixBrush || activeStrokeMode == .sampleOnly) && model.engineBridge.isAttached {
            let updated = model.engineBridge.activePigmentRecipe()
            if activeStrokeMode == .sampleOnly || !updated.isCleanWater {
                model.applyRecipe(updated)
            }
        }
        updateHoverCursorLayers(forceRebuild: false)
    }

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
        hoverPointView = convert(event.locationInWindow, from: nil)
        updateHoverCursorLayers(forceRebuild: false)
    }

    override func mouseMoved(with event: NSEvent) {
        isPointerInside = true
        hoverPointView = convert(event.locationInWindow, from: nil)
        updateHoverCursorLayers(forceRebuild: false)
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        updateHoverCursorLayers(forceRebuild: false)
    }

    override func mouseDown(with event: NSEvent) {
        isPointerInside = true
        hoverPointView = convert(event.locationInWindow, from: nil)
        let pt = trayPoint(from: event)

        if event.modifierFlags.contains(.option) {
            model.sampleMixingTrayOnly(x: Float(pt.x), y: Float(pt.y))
            isStroking = false
            lastTrayPoint = nil
            updateHoverCursorLayers(forceRebuild: false)
            return
        }

        strokeGeneration &+= 1
        pendingCoalescedRefresh = false
        hasUnflushedStrokeSinceRefresh = false
        isStroking = true
        activeStrokeMode = model.mixingTrayMode
        lastTrayPoint = pt
        lastPressure = resolvedPressure(from: event)
        model.strokeMixingTray(
            x: Float(pt.x),
            y: Float(pt.y),
            prevX: Float(pt.x),
            prevY: Float(pt.y),
            pressure: lastPressure,
            isStart: true,
            mode: activeStrokeMode
        )
        lastRefreshTimestamp = CACurrentMediaTime()
        syncPorcelainContents(model.mixingTrayImage)
        updateHoverCursorLayers(forceRebuild: false)
    }

    override func mouseDragged(with event: NSEvent) {
        isPointerInside = true
        hoverPointView = convert(event.locationInWindow, from: nil)
        guard isStroking else {
            updateHoverCursorLayers(forceRebuild: false)
            return
        }

        let pt = trayPoint(from: event)
        let prev = lastTrayPoint ?? pt
        lastTrayPoint = pt
        lastPressure = resolvedPressure(from: event)

        let now = CACurrentMediaTime()
        let elapsed = now - lastRefreshTimestamp
        if elapsed >= Self.minRefreshInterval {
            // At most once per 60 Hz display refresh: stroke + sync recipe + 672² GPU readback
            model.strokeMixingTray(
                x: Float(pt.x),
                y: Float(pt.y),
                prevX: Float(prev.x),
                prevY: Float(prev.y),
                pressure: lastPressure,
                isStart: false,
                mode: activeStrokeMode
            )
            lastRefreshTimestamp = now
            hasUnflushedStrokeSinceRefresh = false
            pendingCoalescedRefresh = false
            syncPorcelainContents(model.mixingTrayImage)
            updateHoverCursorLayers(forceRebuild: false)
            return
        }

        // High-frequency 120–240 Hz intermediate segment: submit GPU mixing stroke directly without
        // triggering a redundant 672² CPU readback, and coalesce a trailing frame refresh.
        model.engineBridge.strokeMixingTray(
            x: Float(pt.x),
            y: Float(pt.y),
            prevX: Float(prev.x),
            prevY: Float(prev.y),
            pressure: lastPressure,
            isStart: false,
            mode: activeStrokeMode
        )
        if activeStrokeMode != .sampleOnly {
            model.markMixingTrayDirty()
        }
        hasUnflushedStrokeSinceRefresh = true

        if !pendingCoalescedRefresh {
            pendingCoalescedRefresh = true
            let gen = strokeGeneration
            let remaining = max(Self.minRefreshInterval - elapsed, 0.002)
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.strokeGeneration == gen else { return }
                    self.pendingCoalescedRefresh = false
                    guard self.hasUnflushedStrokeSinceRefresh else { return }
                    self.flushCoalescedTrayRefresh(syncRecipe: true)
                }
            }
        }
        updateHoverCursorLayers(forceRebuild: false)
    }

    override func mouseUp(with event: NSEvent) {
        let wasStroking = isStroking
        let finishedMode = activeStrokeMode
        let hadPending = hasUnflushedStrokeSinceRefresh

        strokeGeneration &+= 1
        pendingCoalescedRefresh = false
        hasUnflushedStrokeSinceRefresh = false
        isStroking = false
        lastTrayPoint = nil
        lastPressure = 0.68
        hoverPointView = convert(event.locationInWindow, from: nil)

        if wasStroking {
            if finishedMode != .sampleOnly {
                if hadPending {
                    model.refreshMixingTrayImage()
                    syncPorcelainContents(model.mixingTrayImage)
                }
                model.commitMixingTrayStroke()
            }
            if hadPending && (finishedMode == .mixBrush || finishedMode == .sampleOnly) && model.engineBridge.isAttached {
                let updated = model.engineBridge.activePigmentRecipe()
                if finishedMode == .sampleOnly || !updated.isCleanWater {
                    model.applyRecipe(updated)
                }
            }
        }
        updateHoverCursorLayers(forceRebuild: false)
    }

    override func rightMouseDown(with event: NSEvent) {
        isPointerInside = true
        hoverPointView = convert(event.locationInWindow, from: nil)
        let pt = trayPoint(from: event)
        model.sampleMixingTrayOnly(x: Float(pt.x), y: Float(pt.y))
        updateHoverCursorLayers(forceRebuild: false)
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
