import AppKit
import CAvppEngine
import Metal
import QuartzCore
import SwiftUI
import os

private let canvasLogger = Logger(
    subsystem: "org.averypersonalpainter.AVeryPersonalPainter",
    category: "CanvasNSView"
)

/// Smooths anomalous touchdown pressure spikes on the first 1–2 samples (~6–12 ms)
/// reported by Apple Pencil via Sidecar or Bluetooth styluses without penalizing normal strokes.
private struct DownSpikeMitigator {
    private enum Mode {
        case none
        case highTouchdown
        case zeroTouchdown
    }

    private var mode: Mode = .none
    private var strokeStartTime: Double = 0
    private var moveSampleIndex: Int = 0
    private var lastPressure: Float = 0

    mutating func reset() {
        mode = .none
        strokeStartTime = 0
        moveSampleIndex = 0
        lastPressure = 0
    }

    mutating func filter(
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

private enum CanvasInteractionMode {
    case idle
    case painting(pointerKind: PointerKindChoice)
    case panning(lastScreenYDown: CGPoint)
    case rotating(centerYDown: CGPoint, startAngleRad: Float, startUnSnappedRad: Float)
}

@MainActor
final class CanvasNSView: NSView {
    private let model: StudioModel

    private var metalLayerRef: CAMetalLayer?
    private let cursorShadowLayer = CAShapeLayer()
    private let cursorRingLayer = CAShapeLayer()

    private var displayLink: CADisplayLink?
    private var lastDisplayTimestamp: CFTimeInterval = 0
    private var lastTelemetryPollTime: CFTimeInterval = 0
    private var lastSurfaceWidth: UInt32 = 0
    private var lastSurfaceHeight: UInt32 = 0
    private var lastScaleFactor: Float = 0

    private var hoverTrackingArea: NSTrackingArea?
    private var isPointerInside: Bool = false
    private var lastHoverPointView: CGPoint = .zero

    private var interactionMode: CanvasInteractionMode = .idle
    private var mouseCoalescingDisabled: Bool = false

    // Keyboard hold modifiers
    private var isSpaceHeld: Bool = false
    private var isRHeld: Bool = false

    // Cached tablet proximity & tilt state
    private var isTabletInProximity: Bool = false
    private var cachedTabletDeviceType: NSEvent.PointingDeviceType = .pen
    private var cachedTabletDeviceID: Int = 0
    private var lastStylusAltitude: Float = Float.pi * 0.5
    private var lastStylusScreenAzimuth: Float = 0.0
    private var lastStylusBarrelRotation: Float = 0.0

    // Sample deduplication & Sidecar spike mitigation
    private var spikeMitigator = DownSpikeMitigator()
    private var lastEnqueuedTimestamp: Double = -1.0
    private var lastEnqueuedCanvasPos: CGPoint = .zero
    private var lastEnqueuedPhase: UInt8 = 255

    // Trackpad rotation soft-snap state
    private var gestureUnSnappedRotation: Float = 0.0
    private var rotationSnapEngaged: Bool = false

    private var windowResignObserver: NSObjectProtocol?
    private var localKeyMonitor: Any?

    init(model: StudioModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        allowedTouchTypes = [.indirect]
        wantsRestingTouches = false

        model.onBrushVisualChanged = { [weak self] in
            self?.updateHoverCursorGeometry()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { false }
    override var isOpaque: Bool { true }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = MTLCreateSystemDefaultDevice()
        layer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.displaySyncEnabled = true
        layer.presentsWithTransaction = false
        layer.maximumDrawableCount = 3
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        let disabledActions: [String: CAAction] = [
            "path": NSNull(),
            "position": NSNull(),
            "bounds": NSNull(),
            "transform": NSNull(),
            "opacity": NSNull(),
            "hidden": NSNull(),
            "strokeColor": NSNull(),
        ]

        cursorShadowLayer.fillColor = nil
        cursorShadowLayer.strokeColor = NSColor.black.withAlphaComponent(0.38).cgColor
        cursorShadowLayer.lineWidth = 2.4
        cursorShadowLayer.isHidden = true
        cursorShadowLayer.actions = disabledActions

        cursorRingLayer.fillColor = nil
        cursorRingLayer.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        cursorRingLayer.lineWidth = 1.1
        cursorRingLayer.isHidden = true
        cursorRingLayer.actions = disabledActions

        layer.addSublayer(cursorShadowLayer)
        layer.addSublayer(cursorRingLayer)

        metalLayerRef = layer
        return layer
    }

    // MARK: - View & Window Lifecycle

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            tearDownSession()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer = windowResignObserver {
            NotificationCenter.default.removeObserver(observer)
            windowResignObserver = nil
        }

        guard let win = window else { return }
        win.acceptsMouseMovedEvents = true
        win.makeFirstResponder(self)

        windowResignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleWindowResignedKey()
            }
        }

        installLocalKeyMonitorIfNeeded()
        syncDrawableSizeAndEnsureEngine()
    }

    override func layout() {
        super.layout()
        syncDrawableSizeAndEnsureEngine()
        updateOverlayLayerFrames()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncDrawableSizeAndEnsureEngine()
        updateOverlayLayerFrames()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncDrawableSizeAndEnsureEngine()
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

    private func handleWindowResignedKey() {
        isSpaceHeld = false
        isRHeld = false
        cancelActiveInteractionIfNeeded()
        setMouseCoalescingDisabled(false)
        setHoverCursorVisible(false)
    }

    private func tearDownSession() {
        if let observer = windowResignObserver {
            NotificationCenter.default.removeObserver(observer)
            windowResignObserver = nil
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
        cancelActiveInteractionIfNeeded()
        setMouseCoalescingDisabled(false)
        stopDisplayLink()
        model.engineBridge.shutdown()
        lastSurfaceWidth = 0
        lastSurfaceHeight = 0
        lastScaleFactor = 0
    }

    private func installLocalKeyMonitorIfNeeded() {
        guard localKeyMonitor == nil else { return }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self,
                  let win = self.window,
                  event.window === win,
                  win.isKeyWindow,
                  !(win.firstResponder is NSTextView) else {
                return event
            }
            if event.type == .keyDown {
                return self.handleStudioKeyDown(event) ? nil : event
            } else {
                return self.handleStudioKeyUp(event) ? nil : event
            }
        }
    }

    private func updateOverlayLayerFrames() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorShadowLayer.frame = bounds
        cursorRingLayer.frame = bounds
        CATransaction.commit()
    }

    private func syncDrawableSizeAndEnsureEngine() {
        guard let metalLayer = metalLayerRef ?? (self.layer as? CAMetalLayer) else { return }
        metalLayerRef = metalLayer

        let scale = max(
            window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0,
            1.0
        )
        let pixelWidth = UInt32(max((bounds.width * scale).rounded(), 0))
        let pixelHeight = UInt32(max((bounds.height * scale).rounded(), 0))
        guard pixelWidth > 0, pixelHeight > 0 else { return }

        let scaleFloat = Float(scale)
        if metalLayer.contentsScale != scale {
            metalLayer.contentsScale = scale
        }
        let targetDrawableSize = CGSize(width: CGFloat(pixelWidth), height: CGFloat(pixelHeight))
        if metalLayer.drawableSize != targetDrawableSize {
            metalLayer.drawableSize = targetDrawableSize
        }

        if !model.engineBridge.isAttached {
            guard window != nil else { return }
            let attached = model.engineBridge.attach(
                metalLayer: metalLayer,
                surfaceWidth: pixelWidth,
                surfaceHeight: pixelHeight,
                scaleFactor: scaleFloat,
                canvasPreset: model.canvasPreset
            )
            if attached {
                lastSurfaceWidth = pixelWidth
                lastSurfaceHeight = pixelHeight
                lastScaleFactor = scaleFloat
                model.syncEngineConfiguration()
                startDisplayLink()
            } else {
                canvasLogger.error("Failed to attach Rust engine to CAMetalLayer")
            }
            return
        }

        if pixelWidth != lastSurfaceWidth || pixelHeight != lastSurfaceHeight || scaleFloat != lastScaleFactor {
            lastSurfaceWidth = pixelWidth
            lastSurfaceHeight = pixelHeight
            lastScaleFactor = scaleFloat
            model.engineBridge.resizeSurface(
                width: pixelWidth,
                height: pixelHeight,
                scaleFactor: scaleFloat
            )
        }
    }

    // MARK: - ProMotion CADisplayLink (macOS 14+, 60–120 Hz, wgpu-compatible)

    private func startDisplayLink() {
        stopDisplayLink()
        // Use macOS 14+ NSView.displayLink(target:selector:) (`CADisplayLink`) rather than
        // `CAMetalDisplayLink(metalLayer:)` because QuartzCore forbids calling
        // `-[CAMetalLayer nextDrawable]` (used internally by wgpu's Metal Surface) when a
        // `CAMetalDisplayLink` owns the layer. `CADisplayLink` still delivers full ProMotion
        // 120 Hz pacing synchronized to the view's display.
        let link = self.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastDisplayTimestamp = 0
        lastTelemetryPollTime = 0
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        renderDisplayLinkFrame(targetTimestamp: link.targetTimestamp)
    }

    private func renderDisplayLinkFrame(targetTimestamp: CFTimeInterval) {
        guard model.engineBridge.isAttached else { return }

        let dt: Float
        if lastDisplayTimestamp > 0 {
            let delta = targetTimestamp - lastDisplayTimestamp
            if delta.isFinite && delta > 0 {
                dt = Float(min(max(delta, 1.0 / 240.0), 1.0 / 20.0))
            } else {
                dt = 1.0 / 60.0
            }
        } else {
            dt = 1.0 / 60.0
        }
        lastDisplayTimestamp = targetTimestamp

        autoreleasepool {
            _ = model.engineBridge.tickAndRender(dtSec: dt)
        }

        let now = CACurrentMediaTime()
        if now - lastTelemetryPollTime >= (1.0 / 12.0) {
            lastTelemetryPollTime = now
            let snapshot = model.engineBridge.pollTelemetry()
            if snapshot != model.telemetry {
                model.telemetry = snapshot
            }
        }
    }

    // MARK: - Coordinate & Tablet Normalization Helpers

    private func viewPointYDown(from event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }

    private func isTabletPointEvent(_ event: NSEvent) -> Bool {
        switch event.type {
        case .tabletPoint:
            return true
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp,
             .rightMouseDown, .rightMouseDragged, .rightMouseUp,
             .otherMouseDown, .otherMouseDragged, .otherMouseUp,
             .mouseMoved:
            return event.subtype == .tabletPoint
        default:
            return false
        }
    }

    private func resolvePointerKind(for event: NSEvent) -> PointerKindChoice {
        if isTabletPointEvent(event) || isTabletInProximity {
            switch cachedTabletDeviceType {
            case .eraser:
                return .eraser
            default:
                return .pen
            }
        }
        if event.subtype == .mouseEvent {
            return .mouse
        }
        return .trackpad
    }

    /// Normalizes AppKit tablet tilt (`[-1, 1] x [-1, 1]`) into `(altitude: 0..π/2, screenAzimuth: 0..2π)`.
    private func normalizedTilt(from event: NSEvent) -> (altitude: Float, screenAzimuth: Float) {
        let tilt = event.tilt
        let tx = Double(tilt.x)
        let ty = Double(-tilt.y) // AppKit +tilt.y is upward; canvas space is Y-down
        let mag = min(hypot(tx, ty), 1.0)
        if !mag.isFinite || mag < 1e-4 {
            return (Float.pi * 0.5, lastStylusScreenAzimuth)
        }
        let altitude = Float(acos(mag))
        var azimuth = atan2(ty, tx)
        if azimuth < 0 {
            azimuth += 2.0 * .pi
        }
        return (altitude, Float(azimuth))
    }

    private func normalizedBarrelRotation(from event: NSEvent) -> Float {
        let rawDeg = event.rotation
        guard rawDeg.isFinite else { return 0.0 }
        var rad = rawDeg * Float.pi / 180.0
        let twoPi = Float.pi * 2.0
        rad = rad.truncatingRemainder(dividingBy: twoPi)
        if rad < 0 { rad += twoPi }
        return rad
    }

    private func buildStrokeSample(
        from event: NSEvent,
        phase: StrokePhaseChoice,
        pointerKind: PointerKindChoice
    ) -> StrokeSampleC {
        let screenYDown = viewPointYDown(from: event)
        let canvasPos = model.camera.screenToCanvas(
            screenPointYDown: screenYDown,
            viewSize: bounds.size,
            canvasSize: model.activeCanvasSize
        )

        let isTablet = isTabletPointEvent(event)
        let rawPressure: Float
        let altitude: Float
        let screenAzimuth: Float
        let barrelRotation: Float

        if isTablet {
            rawPressure = event.pressure
            let tilt = normalizedTilt(from: event)
            altitude = tilt.altitude
            screenAzimuth = tilt.screenAzimuth
            barrelRotation = normalizedBarrelRotation(from: event)
            lastStylusAltitude = altitude
            lastStylusScreenAzimuth = screenAzimuth
            lastStylusBarrelRotation = barrelRotation
        } else if pointerKind.isStylus {
            rawPressure = event.pressure > 0 ? event.pressure : (phase == .up ? 0.0 : 0.5)
            altitude = lastStylusAltitude
            screenAzimuth = lastStylusScreenAzimuth
            barrelRotation = lastStylusBarrelRotation
        } else {
            rawPressure = (phase == .up || phase == .hover) ? 0.0 : 0.75
            altitude = Float.pi * 0.5
            screenAzimuth = 0.0
            barrelRotation = 0.0
        }

        let mitigatedPressure = spikeMitigator.filter(
            rawPressure: rawPressure,
            phase: phase,
            pointerKind: pointerKind,
            timestamp: event.timestamp
        )
        let canvasAzimuth = model.camera.azimuthToCanvasSpace(screenAzimuth)

        let buttonsMask: UInt16
        if isTablet {
            buttonsMask = UInt16(truncatingIfNeeded: event.buttonMask.rawValue)
        } else {
            buttonsMask = UInt16(truncatingIfNeeded: NSEvent.pressedMouseButtons)
        }

        return StrokeSampleC(
            x: Float(canvasPos.x),
            y: Float(canvasPos.y),
            pressure: mitigatedPressure,
            altitude: altitude,
            azimuth: canvasAzimuth,
            barrel_rotation: barrelRotation,
            time_sec: event.timestamp,
            phase: phase.ffiValue,
            pointer_kind: pointerKind.ffiValue,
            buttons_mask: buttonsMask,
            _reserved: 0
        )
    }

    private func enqueueIfNotDuplicate(_ sample: StrokeSampleC) {
        if sample.phase == StrokePhaseChoice.move.ffiValue,
           lastEnqueuedPhase == sample.phase,
           abs(sample.time_sec - lastEnqueuedTimestamp) < 1e-6,
           abs(Double(sample.x) - Double(lastEnqueuedCanvasPos.x)) < 0.01,
           abs(Double(sample.y) - Double(lastEnqueuedCanvasPos.y)) < 0.01 {
            return
        }
        lastEnqueuedTimestamp = sample.time_sec
        lastEnqueuedCanvasPos = CGPoint(x: Double(sample.x), y: Double(sample.y))
        lastEnqueuedPhase = sample.phase
        model.engineBridge.enqueueStrokeSample(sample)
    }

    private func setMouseCoalescingDisabled(_ disabled: Bool) {
        guard mouseCoalescingDisabled != disabled else { return }
        mouseCoalescingDisabled = disabled
        NSEvent.isMouseCoalescingEnabled = !disabled
    }

    private func setActivelyPainting(_ active: Bool) {
        if model.isActivelyPainting != active {
            model.isActivelyPainting = active
        }
    }

    private func cancelActiveInteractionIfNeeded() {
        if case .painting(let pointerKind) = interactionMode {
            let cancelSample = StrokeSampleC(
                x: Float(lastEnqueuedCanvasPos.x),
                y: Float(lastEnqueuedCanvasPos.y),
                pressure: 0.0,
                altitude: lastStylusAltitude,
                azimuth: model.camera.azimuthToCanvasSpace(lastStylusScreenAzimuth),
                barrel_rotation: lastStylusBarrelRotation,
                time_sec: CACurrentMediaTime(),
                phase: StrokePhaseChoice.cancel.ffiValue,
                pointer_kind: pointerKind.ffiValue,
                buttons_mask: 0,
                _reserved: 0
            )
            model.engineBridge.enqueueStrokeSample(cancelSample)
            spikeMitigator.reset()
        }
        interactionMode = .idle
        setMouseCoalescingDisabled(false)
        setActivelyPainting(false)
    }

    // MARK: - Hover Brush Ring Overlay

    private func setHoverCursorVisible(_ visible: Bool) {
        let shouldShow = visible && !isSpaceHeld && !isRHeld
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorShadowLayer.isHidden = !shouldShow
        cursorRingLayer.isHidden = !shouldShow
        CATransaction.commit()
    }

    private func updateHoverCursor(viewPointAppKit: CGPoint) {
        lastHoverPointView = viewPointAppKit
        updateHoverCursorGeometry()
    }

    private func updateHoverCursorGeometry() {
        guard isPointerInside, !isSpaceHeld, !isRHeld else {
            setHoverCursorVisible(false)
            return
        }
        switch interactionMode {
        case .panning, .rotating:
            setHoverCursorVisible(false)
            return
        case .idle, .painting:
            break
        }

        let scale = model.camera.effectiveScreenScale(
            viewSize: bounds.size,
            canvasSize: model.activeCanvasSize
        )
        let baseRadiusPt = max(Double(model.brushSize) * 0.5 * scale, 2.5)
        let tiltFactor = max(0.0, min(1.0, 1.0 - Double(lastStylusAltitude) / (Double.pi * 0.5)))
        let radiusMajor = baseRadiusPt * (1.0 + 0.45 * tiltFactor)
        let radiusMinor = baseRadiusPt * max(1.0 - 0.18 * tiltFactor, 0.4)

        // Screen-space ellipse angle in AppKit bottom-left coordinates (negate Y-down azimuth)
        let screenAngleAppKit = CGFloat(-lastStylusScreenAzimuth)
        var transform = CGAffineTransform(translationX: lastHoverPointView.x, y: lastHoverPointView.y)
        transform = transform.rotated(by: screenAngleAppKit)

        let rect = CGRect(
            x: -radiusMajor,
            y: -radiusMinor,
            width: radiusMajor * 2.0,
            height: radiusMinor * 2.0
        )
        let path = CGPath(ellipseIn: rect, transform: &transform)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorShadowLayer.path = path
        cursorRingLayer.path = path
        if model.stylusEraserActive {
            cursorRingLayer.lineDashPattern = [4, 3]
            cursorRingLayer.strokeColor = NSColor(srgbRed: 0.98, green: 0.84, blue: 0.55, alpha: 0.95).cgColor
        } else if model.selectedTool == .waterBrush {
            cursorRingLayer.lineDashPattern = nil
            cursorRingLayer.strokeColor = NSColor(srgbRed: 0.72, green: 0.92, blue: 1.0, alpha: 0.95).cgColor
        } else {
            cursorRingLayer.lineDashPattern = nil
            cursorRingLayer.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        }
        cursorShadowLayer.isHidden = false
        cursorRingLayer.isHidden = false
        CATransaction.commit()
    }

    // MARK: - AppKit Mouse, Tablet & Sidecar Events

    override func mouseEntered(with event: NSEvent) {
        // Never access `event.subtype` inside `mouseEntered`/`mouseExited`.
        isPointerInside = true
        let pt = convert(event.locationInWindow, from: nil)
        updateHoverCursor(viewPointAppKit: pt)
    }

    override func mouseExited(with event: NSEvent) {
        // Never access `event.subtype` inside `mouseEntered`/`mouseExited`.
        isPointerInside = false
        setHoverCursorVisible(false)
    }

    override func mouseMoved(with event: NSEvent) {
        isPointerInside = true
        if event.subtype == .tabletProximity {
            handleTabletProximityEvent(event)
        } else if event.subtype == .tabletPoint {
            let tilt = normalizedTilt(from: event)
            lastStylusAltitude = tilt.altitude
            lastStylusScreenAzimuth = tilt.screenAzimuth
            lastStylusBarrelRotation = normalizedBarrelRotation(from: event)
        }
        let pt = convert(event.locationInWindow, from: nil)
        updateHoverCursor(viewPointAppKit: pt)
    }

    override func tabletProximity(with event: NSEvent) {
        handleTabletProximityEvent(event)
    }

    private func handleTabletProximityEvent(_ event: NSEvent) {
        isTabletInProximity = event.isEnteringProximity
        cachedTabletDeviceType = event.pointingDeviceType
        cachedTabletDeviceID = event.deviceID
        model.stylusEraserActive = isTabletInProximity && cachedTabletDeviceType == .eraser
        if !isTabletInProximity {
            lastStylusAltitude = Float.pi * 0.5
        }
        updateHoverCursorGeometry()
    }

    override func tabletPoint(with event: NSEvent) {
        let tilt = normalizedTilt(from: event)
        lastStylusAltitude = tilt.altitude
        lastStylusScreenAzimuth = tilt.screenAzimuth
        lastStylusBarrelRotation = normalizedBarrelRotation(from: event)

        let pt = convert(event.locationInWindow, from: nil)
        updateHoverCursor(viewPointAppKit: pt)

        if case .painting(let pointerKind) = interactionMode {
            let sample = buildStrokeSample(from: event, phase: .move, pointerKind: pointerKind)
            enqueueIfNotDuplicate(sample)
        }
    }

    /// Apple Pencil double-tap via Sidecar toggles Round Brush <-> Water Brush.
    override func changeMode(with event: NSEvent) {
        model.toggleRoundAndWaterBrush()
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        updateHoverCursorGeometry()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)

        if event.subtype == .tabletProximity {
            handleTabletProximityEvent(event)
            return
        }

        let screenYDown = viewPointYDown(from: event)

        if isSpaceHeld {
            interactionMode = .panning(lastScreenYDown: screenYDown)
            NSCursor.closedHand.set()
            setHoverCursorVisible(false)
            return
        }

        if isRHeld {
            let center = CGPoint(x: bounds.width * 0.5, y: bounds.height * 0.5)
            let startAngle = Float(atan2(screenYDown.y - center.y, screenYDown.x - center.x))
            rotationSnapEngaged = abs(model.camera.rotationRad) < 1e-4
            interactionMode = .rotating(
                centerYDown: center,
                startAngleRad: startAngle,
                startUnSnappedRad: model.camera.rotationRad
            )
            setHoverCursorVisible(false)
            return
        }

        let pointerKind = resolvePointerKind(for: event)
        interactionMode = .painting(pointerKind: pointerKind)
        setMouseCoalescingDisabled(true)
        setActivelyPainting(true)

        let sample = buildStrokeSample(from: event, phase: .down, pointerKind: pointerKind)
        enqueueIfNotDuplicate(sample)

        let pt = convert(event.locationInWindow, from: nil)
        isPointerInside = true
        updateHoverCursor(viewPointAppKit: pt)
    }

    override func mouseDragged(with event: NSEvent) {
        let screenYDown = viewPointYDown(from: event)

        switch interactionMode {
        case .idle:
            break

        case .panning(let lastPt):
            let dx = Double(screenYDown.x - lastPt.x)
            let dy = Double(screenYDown.y - lastPt.y)
            var next = model.camera
            next.panByScreenDelta(
                dx: dx,
                dy: dy,
                viewSize: bounds.size,
                canvasSize: model.activeCanvasSize
            )
            model.updateCamera(next)
            interactionMode = .panning(lastScreenYDown: screenYDown)

        case .rotating(let center, let startAngle, let startUnSnapped):
            let currentAngle = Float(atan2(screenYDown.y - center.y, screenYDown.x - center.x))
            let delta = currentAngle - startAngle
            let unSnapped = ViewportCamera.normalizedAngle(startUnSnapped + delta)
            applyRotationWithSoftSnap(
                unSnappedRad: unSnapped,
                anchorScreenYDown: center
            )

        case .painting(let pointerKind):
            let sample = buildStrokeSample(from: event, phase: .move, pointerKind: pointerKind)
            enqueueIfNotDuplicate(sample)
            let pt = convert(event.locationInWindow, from: nil)
            updateHoverCursor(viewPointAppKit: pt)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            interactionMode = .idle
            setMouseCoalescingDisabled(false)
            setActivelyPainting(false)
            if isSpaceHeld {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
            updateHoverCursorGeometry()
        }

        if case .painting(let pointerKind) = interactionMode {
            let sample = buildStrokeSample(from: event, phase: .up, pointerKind: pointerKind)
            enqueueIfNotDuplicate(sample)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let screenYDown = viewPointYDown(from: event)
        interactionMode = .panning(lastScreenYDown: screenYDown)
        NSCursor.closedHand.set()
        setHoverCursorVisible(false)
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard case .panning(let lastPt) = interactionMode else { return }
        let screenYDown = viewPointYDown(from: event)
        var next = model.camera
        next.panByScreenDelta(
            dx: Double(screenYDown.x - lastPt.x),
            dy: Double(screenYDown.y - lastPt.y),
            viewSize: bounds.size,
            canvasSize: model.activeCanvasSize
        )
        model.updateCamera(next)
        interactionMode = .panning(lastScreenYDown: screenYDown)
    }

    override func otherMouseUp(with event: NSEvent) {
        if case .panning = interactionMode {
            interactionMode = .idle
            NSCursor.arrow.set()
            updateHoverCursorGeometry()
        }
    }

    // MARK: - Trackpad & Mouse Navigation Gestures

    override func scrollWheel(with event: NSEvent) {
        let screenYDown = viewPointYDown(from: event)

        // Option + scroll wheel provides convenient mouse-wheel zoom around pointer.
        if event.modifierFlags.contains(.option) {
            let rawDelta = event.hasPreciseScrollingDeltas
                ? Double(event.scrollingDeltaY) * 0.005
                : Double(event.scrollingDeltaY) * 0.08
            let factor = exp(rawDelta)
            applyZoom(factor: factor, anchorScreenYDown: screenYDown)
            return
        }

        let multiplier: Double = event.hasPreciseScrollingDeltas ? 1.0 : 14.0
        let dx = Double(event.scrollingDeltaX) * multiplier
        let dy = Double(event.scrollingDeltaY) * multiplier
        guard abs(dx) > 1e-4 || abs(dy) > 1e-4 else { return }

        var next = model.camera
        next.panByScreenDelta(
            dx: dx,
            dy: dy,
            viewSize: bounds.size,
            canvasSize: model.activeCanvasSize
        )
        model.updateCamera(next)
    }

    override func magnify(with event: NSEvent) {
        let factor = exp(Double(event.magnification))
        let screenYDown = viewPointYDown(from: event)
        applyZoom(factor: factor, anchorScreenYDown: screenYDown)
    }

    override func rotate(with event: NSEvent) {
        if event.phase == .began {
            gestureUnSnappedRotation = model.camera.rotationRad
            rotationSnapEngaged = abs(model.camera.rotationRad) < 1e-4
        }

        // AppKit rotation is degrees CCW; Y-down canvas rotation is radians CW.
        let deltaRad = Float(-Double(event.rotation) * .pi / 180.0)
        gestureUnSnappedRotation = ViewportCamera.normalizedAngle(gestureUnSnappedRotation + deltaRad)

        let screenYDown = viewPointYDown(from: event)
        applyRotationWithSoftSnap(
            unSnappedRad: gestureUnSnappedRotation,
            anchorScreenYDown: screenYDown
        )

        if event.phase == .ended || event.phase == .cancelled {
            gestureUnSnappedRotation = model.camera.rotationRad
        }
    }

    private func applyZoom(factor: Double, anchorScreenYDown: CGPoint) {
        guard factor.isFinite, factor > 0 else { return }
        let canvasSize = model.activeCanvasSize
        let anchorCanvas = model.camera.screenToCanvas(
            screenPointYDown: anchorScreenYDown,
            viewSize: bounds.size,
            canvasSize: canvasSize
        )
        var next = model.camera
        next.zoom = min(
            max(Float(Double(next.zoom) * factor), ViewportCamera.minZoom),
            ViewportCamera.maxZoom
        )
        next.anchorCanvasPoint(
            anchorCanvas,
            at: anchorScreenYDown,
            viewSize: bounds.size,
            canvasSize: canvasSize
        )
        model.updateCamera(next)
    }

    private func applyRotationWithSoftSnap(unSnappedRad: Float, anchorScreenYDown: CGPoint) {
        let withinSnap = abs(unSnappedRad) <= ViewportCamera.rotationSnapThresholdRad
        let targetRad: Float
        if withinSnap {
            if !rotationSnapEngaged {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                rotationSnapEngaged = true
            }
            targetRad = 0.0
        } else {
            rotationSnapEngaged = false
            targetRad = unSnappedRad
        }

        let canvasSize = model.activeCanvasSize
        let anchorCanvas = model.camera.screenToCanvas(
            screenPointYDown: anchorScreenYDown,
            viewSize: bounds.size,
            canvasSize: canvasSize
        )
        var next = model.camera
        next.rotationRad = targetRad
        next.anchorCanvasPoint(
            anchorCanvas,
            at: anchorScreenYDown,
            viewSize: bounds.size,
            canvasSize: canvasSize
        )
        model.updateCamera(next)
    }

    // MARK: - Keyboard Shortcuts

    override func keyDown(with event: NSEvent) {
        if !handleStudioKeyDown(event) {
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if !handleStudioKeyUp(event) {
            super.keyUp(with: event)
        }
    }

    private func handleStudioKeyDown(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])

        // Space hold for canvas pan
        if event.keyCode == 49 && modifiers.isEmpty {
            if !isSpaceHeld {
                isSpaceHeld = true
                if case .idle = interactionMode {
                    NSCursor.openHand.set()
                    setHoverCursorVisible(false)
                }
            }
            return true
        }

        // Tab -> Focus mode (hide/show studio rail & HUD)
        if event.keyCode == 48 && modifiers.isEmpty {
            if !event.isARepeat {
                model.toggleFocusMode()
            }
            return true
        }

        guard modifiers.isEmpty, let chars = event.charactersIgnoringModifiers?.lowercased() else {
            return false
        }

        switch chars {
        case "r":
            if !isRHeld {
                isRHeld = true
                if case .idle = interactionMode {
                    NSCursor.crosshair.set()
                    setHoverCursorVisible(false)
                }
            }
            return true
        case "d":
            if !event.isARepeat {
                model.dryInstantly()
            }
            return true
        case "w":
            if !event.isARepeat {
                model.toggleRoundAndWaterBrush()
                updateHoverCursorGeometry()
            }
            return true
        case "f":
            if !event.isARepeat {
                model.toggleFlipX()
            }
            return true
        case "0":
            if !event.isARepeat {
                model.resetCamera()
            }
            return true
        case "[":
            model.adjustBrushSize(byMultiplier: 1.0 / 1.15)
            return true
        case "]":
            model.adjustBrushSize(byMultiplier: 1.15)
            return true
        default:
            return false
        }
    }

    private func handleStudioKeyUp(_ event: NSEvent) -> Bool {
        if event.keyCode == 49 {
            isSpaceHeld = false
            if case .idle = interactionMode {
                NSCursor.arrow.set()
                updateHoverCursorGeometry()
            }
            return true
        }

        if event.charactersIgnoringModifiers?.lowercased() == "r" {
            isRHeld = false
            if case .idle = interactionMode {
                NSCursor.arrow.set()
                updateHoverCursorGeometry()
            }
            return true
        }

        return false
    }
}

struct CanvasRepresentable: NSViewRepresentable {
    let model: StudioModel

    func makeNSView(context: Context) -> CanvasNSView {
        CanvasNSView(model: model)
    }

    func updateNSView(_ nsView: CanvasNSView, context: Context) {
        // State synchronization flows directly via `StudioModel` and `EngineBridge`
        // without triggering SwiftUI layout churn on the Metal canvas.
    }
}
