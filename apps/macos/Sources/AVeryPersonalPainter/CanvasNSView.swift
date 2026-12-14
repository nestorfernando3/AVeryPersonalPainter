import AVeryPersonalPainterCore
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

private enum CanvasInteractionMode {
    case idle
    case painting(pointerKind: PointerKindChoice)
    case panning(lastScreenYDown: CGPoint)
    case rotating(centerYDown: CGPoint, startAngleRad: Float, startUnSnappedRad: Float)
    case adjustingBrush(anchorYDown: CGPoint, startSize: Float, startWater: Float)
    case radialGesture(originYDown: CGPoint)
}

private struct HoverCursorVisualKey: Equatable {
    let cursorStyle: CursorStyleChoice
    let majorQ: Int
    let minorQ: Int
    let angleQ: Int
    let tool: ToolChoice
    let stylusEraser: Bool
    let showWetArcs: Bool
    let waterQ: Int
    let pigmentQ: Int
    let swatchRQ: Int
    let swatchGQ: Int
    let swatchBQ: Int
}

@MainActor
final class CanvasNSView: NSView {
    private static let eraserRingCGColor = NSColor(srgbRed: 0.98, green: 0.84, blue: 0.55, alpha: 0.95).cgColor
    private static let waterRingCGColor = NSColor(srgbRed: 0.72, green: 0.92, blue: 1.0, alpha: 0.95).cgColor
    private static let graphiteRingCGColor = NSColor(srgbRed: 0.82, green: 0.82, blue: 0.84, alpha: 0.92).cgColor
    private static let defaultRingCGColor = NSColor.white.withAlphaComponent(0.92).cgColor
    private static let maskingRingCGColor = NSColor(srgbRed: 0.96, green: 0.80, blue: 0.30, alpha: 0.95).cgColor

    private let model: StudioModel

    private var metalLayerRef: CAMetalLayer?
    private let cursorShadowLayer = CAShapeLayer()
    private let cursorRingLayer = CAShapeLayer()
    private let waterArcShadowLayer = CAShapeLayer()
    private let waterArcLayer = CAShapeLayer()
    private let pigmentArcShadowLayer = CAShapeLayer()
    private let pigmentArcLayer = CAShapeLayer()
    private var lastCursorVisualKey: HoverCursorVisualKey?
    private var hasVisibleWaterArc: Bool = false
    private var hasVisiblePigmentArc: Bool = false

    private var displayLink: CADisplayLink?
    private var lastDisplayTimestamp: CFTimeInterval = 0
    private var lastTelemetryPollTime: CFTimeInterval = 0
    private var frameSchedulingPolicy = CanvasFrameSchedulingPolicy()
    private var currentFrameRateTier: CanvasFrameRateTier = .passiveSimulation60Hz
    private var lastCameraGestureTimestamp: CFTimeInterval = 0
    private var lastSurfaceWidth: UInt32 = 0
    private var lastSurfaceHeight: UInt32 = 0
    private var lastScaleFactor: Float = 0

    // Coalescing caches for 240 Hz pointer/tablet events
    private var hoverCursorGeometryDirty: Bool = false
    private var lastCursorGeometryRebuildTime: CFTimeInterval = 0
    private var lastLivePressurePublishTime: CFTimeInterval = 0
    private var cachedHitTestLocation: CGPoint = .zero
    private var cachedHitTestTimestamp: CFTimeInterval = -1
    private var cachedHitTestResult: Bool = false
    private static let minIdleCursorRebuildInterval: CFTimeInterval = 1.0 / 90.0
    private static let minLivePressurePublishInterval: CFTimeInterval = 1.0 / 45.0
    private static let hitTestCacheMaxAge: CFTimeInterval = 1.0 / 30.0
    private static let hitTestCacheMaxDistance: CGFloat = 4.0
    private static let cameraGestureHoldSeconds: CFTimeInterval = 0.15

    private var hoverTrackingArea: NSTrackingArea?
    private var isPointerInside: Bool = false
    private var lastHoverPointView: CGPoint = .zero

    private var interactionMode: CanvasInteractionMode = .idle
    private var mouseCoalescingDisabled: Bool = false

    // Keyboard hold modifiers
    private var isSpaceHeld: Bool = false
    private var isRHeld: Bool = false
    private var isIHeld: Bool = false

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
    private var windowBecomeKeyObserver: NSObjectProtocol?
    private var windowOcclusionObserver: NSObjectProtocol?
    private var windowWillMiniaturizeObserver: NSObjectProtocol?
    private var windowDidDeminiaturizeObserver: NSObjectProtocol?
    private var appDidHideObserver: NSObjectProtocol?
    private var appDidUnhideObserver: NSObjectProtocol?

    init(model: StudioModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        allowedTouchTypes = [.indirect]
        wantsRestingTouches = false
        wireModelCallbacks()
    }

    private func wireModelCallbacks() {
        model.engineBridge.onCanvasNeedsRedraw = { [weak self] in
            guard let self else { return }
            let interactive = self.model.isActivelyPainting
                || !self.isInteractionIdle
                || self.isCameraGestureActive
                || self.model.engineBridge.hasQueuedStrokeSamples
            self.requestCanvasRedraw(interactive: interactive)
        }
        model.engineBridge.onBackgroundIOChanged = { [weak self] isPerformingIO in
            guard let self else { return }
            if isPerformingIO {
                self.displayLink?.isPaused = true
            } else {
                self.requestCanvasRedraw(interactive: false)
            }
        }
        model.onBrushVisualChanged = { [weak self] in
            self?.updateHoverCursorGeometry(forceImmediate: true)
        }
        model.onRequestCanvasSample = { [weak self] in
            guard let self else { return }
            if self.isPointerInside {
                self.performPhysicalSample(atScreenYDown: self.currentHoverYDown())
            } else {
                self.model.showToast(
                    message: StudioL10n.string("Muestreo físico (I)"),
                    detail: StudioL10n.string("Sitúa el cursor sobre el pliego y pulsa I")
                )
            }
        }
        model.onRecreateEngineRequested = { [weak self] in
            guard let self else {
                return .failure(
                    EngineError(
                        status: .gpuError,
                        diagnosticMessage: StudioL10n.string("La vista del lienzo Metal ya no está disponible.")
                    )
                )
            }
            return self.recreateMetalEngine()
        }
    }

    private func performCanvasAnimation(_ animation: Animation?, _ body: () -> Void) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            body()
        } else {
            withAnimation(animation, body)
        }
    }

    private func resetHeldKeyboardModifiers() {
        let wasHolding = isSpaceHeld || isRHeld || isIHeld
        isSpaceHeld = false
        isRHeld = false
        isIHeld = false
        if wasHolding, case .idle = interactionMode {
            NSCursor.arrow.set()
            updateHoverCursorGeometry()
        }
    }

    override func resignFirstResponder() -> Bool {
        resetHeldKeyboardModifiers()
        return super.resignFirstResponder()
    }

    // MARK: - VoiceOver Accessibility

    override func isAccessibilityElement() -> Bool {
        true
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .image
    }

    override func accessibilityRoleDescription() -> String? {
        StudioL10n.string("Lienzo de pintura")
    }

    override func accessibilityLabel() -> String? {
        StudioL10n.string("Lienzo de acuarela y grafito, \(model.documentDisplayTitle)")
    }

    override func accessibilityValue() -> Any? {
        let zoomPct = Int((Double(model.camera.zoom) * 100.0).rounded())
        let layerName = model.activeLayer?.name ?? StudioL10n.string("Capa 1")
        return StudioL10n.string(
            "Formato \(model.canvasPreset.label), soporte \(model.supportKind.label), útil \(model.selectedTool.name), pigmento \(model.activeRecipeTitle), capa \(layerName), estado \(model.wetStatus.label), zoom \(zoomPct)%"
        )
    }

    override func accessibilityHelp() -> String? {
        StudioL10n.string(
            "Superficie interactiva de pintura física. Con el lienzo enfocado, usa B para útiles, P para paleta, W para enjuagar, D para secar y Espacio más arrastrar para desplazar."
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { false }
    override var isOpaque: Bool { false }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = MTLCreateSystemDefaultDevice()
        layer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.displaySyncEnabled = true
        layer.presentsWithTransaction = false
        layer.maximumDrawableCount = 3
        layer.framebufferOnly = true
        layer.isOpaque = false
        layer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        let disabledActions: [String: CAAction] = [
            "path": NSNull(),
            "position": NSNull(),
            "bounds": NSNull(),
            "transform": NSNull(),
            "opacity": NSNull(),
            "hidden": NSNull(),
            "strokeColor": NSNull(),
            "fillColor": NSNull(),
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

        let ceruleanCG = NSColor(displayP3Red: 0.220, green: 0.635, blue: 0.910, alpha: 0.94).cgColor

        waterArcShadowLayer.fillColor = nil
        waterArcShadowLayer.strokeColor = NSColor.black.withAlphaComponent(0.28).cgColor
        waterArcShadowLayer.lineWidth = 3.0
        waterArcShadowLayer.lineCap = .round
        waterArcShadowLayer.isHidden = true
        waterArcShadowLayer.actions = disabledActions

        waterArcLayer.fillColor = nil
        waterArcLayer.strokeColor = ceruleanCG
        waterArcLayer.lineWidth = 1.75
        waterArcLayer.lineCap = .round
        waterArcLayer.isHidden = true
        waterArcLayer.actions = disabledActions

        pigmentArcShadowLayer.fillColor = nil
        pigmentArcShadowLayer.strokeColor = NSColor.black.withAlphaComponent(0.28).cgColor
        pigmentArcShadowLayer.lineWidth = 3.0
        pigmentArcShadowLayer.lineCap = .round
        pigmentArcShadowLayer.isHidden = true
        pigmentArcShadowLayer.actions = disabledActions

        pigmentArcLayer.fillColor = nil
        pigmentArcLayer.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        pigmentArcLayer.lineWidth = 1.75
        pigmentArcLayer.lineCap = .round
        pigmentArcLayer.isHidden = true
        pigmentArcLayer.actions = disabledActions

        for sublayer in [
            cursorShadowLayer,
            cursorRingLayer,
            waterArcShadowLayer,
            waterArcLayer,
            pigmentArcShadowLayer,
            pigmentArcLayer,
        ] {
            sublayer.bounds = .zero
            sublayer.anchorPoint = .zero
            sublayer.masksToBounds = false
            layer.addSublayer(sublayer)
        }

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

    private func removeLifecycleObservers() {
        let center = NotificationCenter.default
        if let observer = windowResignObserver {
            center.removeObserver(observer)
            windowResignObserver = nil
        }
        if let observer = windowBecomeKeyObserver {
            center.removeObserver(observer)
            windowBecomeKeyObserver = nil
        }
        if let observer = windowOcclusionObserver {
            center.removeObserver(observer)
            windowOcclusionObserver = nil
        }
        if let observer = windowWillMiniaturizeObserver {
            center.removeObserver(observer)
            windowWillMiniaturizeObserver = nil
        }
        if let observer = windowDidDeminiaturizeObserver {
            center.removeObserver(observer)
            windowDidDeminiaturizeObserver = nil
        }
        if let observer = appDidHideObserver {
            center.removeObserver(observer)
            appDidHideObserver = nil
        }
        if let observer = appDidUnhideObserver {
            center.removeObserver(observer)
            appDidUnhideObserver = nil
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeLifecycleObservers()

        guard let win = window else { return }
        win.acceptsMouseMovedEvents = true
        win.makeFirstResponder(self)
        // Re-wire model callbacks so re-hosting this view after teardown cleanly restores redraws.
        wireModelCallbacks()

        let center = NotificationCenter.default
        windowResignObserver = center.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleWindowResignedKey()
            }
        }
        windowBecomeKeyObserver = center.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.requestCanvasRedraw(interactive: false)
            }
        }
        windowOcclusionObserver = center.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isCanvasVisibleForRendering {
                    self.requestCanvasRedraw(interactive: false)
                } else {
                    self.displayLink?.isPaused = true
                }
            }
        }
        windowWillMiniaturizeObserver = center.addObserver(
            forName: NSWindow.willMiniaturizeNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.displayLink?.isPaused = true
            }
        }
        windowDidDeminiaturizeObserver = center.addObserver(
            forName: NSWindow.didDeminiaturizeNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.requestCanvasRedraw(interactive: false)
            }
        }
        appDidHideObserver = center.addObserver(
            forName: NSApplication.didHideNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.displayLink?.isPaused = true
            }
        }
        appDidUnhideObserver = center.addObserver(
            forName: NSApplication.didUnhideNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.requestCanvasRedraw(interactive: false)
            }
        }

        syncDrawableSizeAndEnsureEngine()
        requestCanvasRedraw(interactive: false)
    }

    override func layout() {
        super.layout()
        invalidateHitTestCache()
        if bounds.size.width > 0 && bounds.size.height > 0 && model.viewportViewSize != bounds.size {
            model.viewportViewSize = bounds.size
        }
        syncDrawableSizeAndEnsureEngine()
        updateOverlayLayerFrames()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        invalidateHitTestCache()
        if newSize.width > 0 && newSize.height > 0 && model.viewportViewSize != newSize {
            model.viewportViewSize = newSize
        }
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
        isIHeld = false
        isPointerInside = false
        invalidateHitTestCache()
        model.optionDragHUD = nil
        model.closeRadialMenu()
        cancelActiveInteractionIfNeeded()
        setMouseCoalescingDisabled(false)
        setHoverCursorVisible(false)
    }

    private func tearDownSession() {
        isPointerInside = false
        invalidateHitTestCache()
        setHoverCursorVisible(false)
        removeLifecycleObservers()
        resetHeldKeyboardModifiers()
        model.engineBridge.onCanvasNeedsRedraw = nil
        model.engineBridge.onBackgroundIOChanged = nil
        model.onBrushVisualChanged = nil
        model.onRequestCanvasSample = nil
        model.onRecreateEngineRequested = nil
        cancelActiveInteractionIfNeeded()
        setMouseCoalescingDisabled(false)
        stopDisplayLink()
        model.engineBridge.shutdown()
        lastSurfaceWidth = 0
        lastSurfaceHeight = 0
        lastScaleFactor = 0
    }

    private func updateOverlayLayerFrames() {
        // Overlay CAShapeLayers use `(0, 0)`-centered paths and translate purely via `.position`,
        // avoiding frame/path reallocations on view resize and pointer motion.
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
            let result = model.engineBridge.attachWithResult(
                metalLayer: metalLayer,
                surfaceWidth: pixelWidth,
                surfaceHeight: pixelHeight,
                scaleFactor: scaleFloat,
                canvasPreset: model.canvasPreset
            )
            switch result {
            case .success:
                lastSurfaceWidth = pixelWidth
                lastSurfaceHeight = pixelHeight
                lastScaleFactor = scaleFloat
                model.syncEngineConfiguration()
                model.handleEngineAttached()
                startDisplayLink()
            case .failure(let error):
                canvasLogger.error("Failed to attach Rust engine to CAMetalLayer: \(error.userFacingDiagnosticDetail, privacy: .public)")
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

    private func recreateMetalEngine() -> Result<Void, EngineError> {
        guard !model.engineBridge.isPerformingBackgroundIO else {
            return .failure(.operationAlreadyInProgress())
        }
        guard let metalLayer = metalLayerRef ?? (self.layer as? CAMetalLayer) else {
            return .failure(
                EngineError(
                    status: .gpuError,
                    diagnosticMessage: StudioL10n.string("No hay una superficie Metal activa disponible para recrear el motor gráfico.")
                )
            )
        }
        stopDisplayLink()
        let scale = max(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0, 1.0)
        let pixelWidth = max(UInt32(max((bounds.width * scale).rounded(), 1)), max(lastSurfaceWidth, 1))
        let pixelHeight = max(UInt32(max((bounds.height * scale).rounded(), 1)), max(lastSurfaceHeight, 1))
        let scaleFloat = Float(scale)
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: CGFloat(pixelWidth), height: CGFloat(pixelHeight))

        let result = model.engineBridge.attachWithResult(
            metalLayer: metalLayer,
            surfaceWidth: pixelWidth,
            surfaceHeight: pixelHeight,
            scaleFactor: scaleFloat,
            canvasPreset: model.canvasPreset
        )
        if case .success = result {
            lastSurfaceWidth = pixelWidth
            lastSurfaceHeight = pixelHeight
            lastScaleFactor = scaleFloat
            startDisplayLink()
            requestCanvasRedraw(interactive: false)
        }
        return result
    }

    // MARK: - ProMotion CADisplayLink (macOS 14+, Dynamic 30–120 Hz, wgpu-compatible)

    private var isCameraGestureActive: Bool {
        switch interactionMode {
        case .panning, .rotating:
            return true
        case .idle, .painting, .adjustingBrush, .radialGesture:
            return (CACurrentMediaTime() - lastCameraGestureTimestamp) < Self.cameraGestureHoldSeconds
        }
    }

    private var isCanvasVisibleForRendering: Bool {
        guard let win = window else { return false }
        return win.occlusionState.contains(.visible)
            && !win.isMiniaturized
            && !NSApp.isHidden
            && !model.engineBridge.isPerformingBackgroundIO
    }

    private func currentSchedulingInput() -> CanvasFrameSchedulingInput {
        let latest = model.latestTelemetry
        let win = window
        return CanvasFrameSchedulingInput(
            isWindowVisible: win?.occlusionState.contains(.visible) == true,
            isWindowMiniaturized: win?.isMiniaturized == true,
            isAppHidden: NSApp.isHidden,
            isPerformingBackgroundIO: model.engineBridge.isPerformingBackgroundIO,
            isActivelyPainting: model.isActivelyPainting,
            isCameraGestureActive: isCameraGestureActive,
            hasPendingInteractiveMotion: !isInteractionIdle || model.engineBridge.hasQueuedStrokeSamples,
            hasGravityTilt: hypot(model.gravityX, model.gravityY) > 1e-3,
            wetStatus: latest.wetStatus,
            activeTiles: latest.activeTiles,
            simHz: latest.simHz,
            showTelemetryHUD: model.showTelemetryHUD
        )
    }

    private func applyFrameSchedulingDecision(_ decision: CanvasFrameSchedulingDecision) {
        guard let link = displayLink else { return }
        if currentFrameRateTier != decision.frameRateTier {
            currentFrameRateTier = decision.frameRateTier
            link.preferredFrameRateRange = decision.frameRateTier.frameRateRange
        }
        if decision.shouldPause {
            if !link.isPaused {
                link.isPaused = true
            }
        } else if link.isPaused {
            lastDisplayTimestamp = 0
            link.isPaused = false
        }
    }

    private func startDisplayLink() {
        stopDisplayLink()
        // CRITICAL: Keep NSView.displayLink(target:selector:) (`CADisplayLink`) rather than
        // `CAMetalDisplayLink(metalLayer:)` because QuartzCore throws NSInternalInconsistencyException
        // when wgpu's Metal Surface calls `-[CAMetalLayer nextDrawable]`.
        let link = self.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        currentFrameRateTier = .passiveSimulation60Hz
        link.preferredFrameRateRange = currentFrameRateTier.frameRateRange
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastDisplayTimestamp = 0
        lastTelemetryPollTime = 0
        frameSchedulingPolicy = CanvasFrameSchedulingPolicy()
        if !isCanvasVisibleForRendering {
            link.isPaused = true
        }
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func requestCanvasRedraw(interactive: Bool = false) {
        let decision = frameSchedulingPolicy.recordRedrawRequest(
            interactive: interactive,
            input: currentSchedulingInput()
        )
        applyFrameSchedulingDecision(decision)
    }

    private var isInteractionIdle: Bool {
        if case .idle = interactionMode { return true }
        return false
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        renderDisplayLinkFrame(targetTimestamp: link.targetTimestamp)
    }

    private func renderDisplayLinkFrame(targetTimestamp: CFTimeInterval) {
        guard model.engineBridge.isAttached else {
            displayLink?.isPaused = true
            return
        }
        if !isCanvasVisibleForRendering {
            displayLink?.isPaused = true
            return
        }
        if model.engineBridge.isDeviceLost || model.engineBridge.isPoisoned {
            _ = model.engineBridge.inspectEngineHealth()
            displayLink?.isPaused = true
            return
        }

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
        let pollInterval = model.isActivelyPainting ? (1.0 / 30.0) : (1.0 / 12.0)
        let forceFinalPoll = frameSchedulingPolicy.idleFramesRemaining <= 1
        if forceFinalPoll || (now - lastTelemetryPollTime >= pollInterval) {
            lastTelemetryPollTime = now
            let prevWater = model.latestTelemetry.brushWaterRemaining
            let prevPigment = model.latestTelemetry.brushPigmentRemaining
            let snapshot = model.engineBridge.pollTelemetry()
            model.handlePolledTelemetry(snapshot)
            if isPointerInside && (
                abs(snapshot.brushWaterRemaining - prevWater) > 0.005
                || abs(snapshot.brushPigmentRemaining - prevPigment) > 0.005
            ) {
                hoverCursorGeometryDirty = true
            }
        }

        // Apply any coalesced hover/stylus cursor geometry rebuild at display-link cadence
        // (60–120 Hz) rather than rebuilding CGPaths on every 240 Hz tablet event.
        if hoverCursorGeometryDirty {
            updateHoverCursorGeometry(forceImmediate: true)
        }

        let decision = frameSchedulingPolicy.evaluateAfterFrame(input: currentSchedulingInput())
        applyFrameSchedulingDecision(decision)
    }

    // MARK: - Coordinate & Tablet Normalization Helpers

    private func viewPointYDown(from event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }

    private func currentHoverYDown() -> CGPoint {
        CGPoint(x: lastHoverPointView.x, y: bounds.height - lastHoverPointView.y)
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

    private func normalizedTilt(from event: NSEvent) -> (altitude: Float, screenAzimuth: Float) {
        let tilt = event.tilt
        let tx = Double(tilt.x)
        let ty = Double(-tilt.y)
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
        model.brushSettings.isInteractiveBrushAdjustmentActive = false
        model.optionDragHUD = nil
        publishLiveStylusPressure(0.0, force: true)
        setMouseCoalescingDisabled(false)
        setActivelyPainting(false)
    }

    private func publishLiveStylusPressure(_ pressure: Float, force: Bool = false) {
        if !force {
            guard model.isBrushDynamicsPopoverOpen else { return }
            let now = CACurrentMediaTime()
            guard (now - lastLivePressurePublishTime) >= Self.minLivePressurePublishInterval,
                  abs(model.liveStylusPressure - pressure) > 0.005 else {
                return
            }
            lastLivePressurePublishTime = now
            model.liveStylusPressure = pressure
            return
        }
        if model.liveStylusPressure != pressure {
            lastLivePressurePublishTime = CACurrentMediaTime()
            model.liveStylusPressure = pressure
        }
    }

    // MARK: - Hover Brush Ring, Reservoir Micro-Arcs & Fine Dot Cursor Overlay

    private func invalidateHitTestCache() {
        cachedHitTestTimestamp = -1
    }

    private func setHoverCursorVisible(_ visible: Bool) {
        let shouldShow = visible && !isSpaceHeld && !isRHeld && !model.radialMenu.isOpen
        if !shouldShow {
            hoverCursorGeometryDirty = false
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorShadowLayer.isHidden = !shouldShow
        cursorRingLayer.isHidden = !shouldShow
        if !shouldShow {
            waterArcShadowLayer.isHidden = true
            waterArcLayer.isHidden = true
            pigmentArcShadowLayer.isHidden = true
            pigmentArcLayer.isHidden = true
        }
        CATransaction.commit()
    }

    private func isUnobstructedCanvasPoint(windowLocation: CGPoint, forceFresh: Bool = false) -> Bool {
        guard let win = window, win.isKeyWindow, win.attachedSheet == nil else {
            return false
        }
        let pt = convert(windowLocation, from: nil)
        guard bounds.contains(pt) else { return false }

        let now = CACurrentMediaTime()
        if !forceFresh,
           cachedHitTestTimestamp >= 0,
           (now - cachedHitTestTimestamp) < Self.hitTestCacheMaxAge,
           hypot(windowLocation.x - cachedHitTestLocation.x, windowLocation.y - cachedHitTestLocation.y)
               < Self.hitTestCacheMaxDistance {
            return cachedHitTestResult
        }

        var unobstructed = true
        if let contentView = win.contentView {
            let ptInSuper = contentView.superview?.convert(windowLocation, from: nil) ?? windowLocation
            if let hit = contentView.hitTest(ptInSuper) {
                unobstructed = (hit === self || hit.isDescendant(of: self))
            }
        }
        cachedHitTestLocation = windowLocation
        cachedHitTestTimestamp = now
        cachedHitTestResult = unobstructed
        return unobstructed
    }

    private func updateHoverCursorPositionFast(_ pos: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorShadowLayer.position = pos
        cursorRingLayer.position = pos
        cursorShadowLayer.isHidden = false
        cursorRingLayer.isHidden = false
        if hasVisibleWaterArc {
            waterArcShadowLayer.position = pos
            waterArcLayer.position = pos
            waterArcShadowLayer.isHidden = false
            waterArcLayer.isHidden = false
        }
        if hasVisiblePigmentArc {
            pigmentArcShadowLayer.position = pos
            pigmentArcLayer.position = pos
            pigmentArcShadowLayer.isHidden = false
            pigmentArcLayer.isHidden = false
        }
        CATransaction.commit()
    }

    private func updateHoverCursor(viewPointAppKit: CGPoint) {
        lastHoverPointView = viewPointAppKit
        // Coalesce full CGPath/tilt/arc geometry rebuilds to display-link cadence (or <=90 Hz when
        // displayLink is paused on a dry idle canvas) while keeping layer position 1:1 responsive.
        if lastCursorVisualKey != nil,
           isPointerInside,
           window?.isKeyWindow == true,
           window?.attachedSheet == nil,
           bounds.contains(viewPointAppKit),
           !isSpaceHeld,
           !isRHeld,
           !model.radialMenu.isOpen {
            switch interactionMode {
            case .panning, .rotating, .radialGesture:
                setHoverCursorVisible(false)
                return
            case .idle, .painting, .adjustingBrush:
                break
            }
            if let link = displayLink, !link.isPaused {
                updateHoverCursorPositionFast(viewPointAppKit)
                hoverCursorGeometryDirty = true
                return
            }
            let now = CACurrentMediaTime()
            if (now - lastCursorGeometryRebuildTime) < Self.minIdleCursorRebuildInterval {
                updateHoverCursorPositionFast(viewPointAppKit)
                return
            }
        }
        updateHoverCursorGeometry(forceImmediate: true)
    }

    private func updateHoverCursorGeometry(forceImmediate: Bool = true) {
        if !forceImmediate, let link = displayLink, !link.isPaused {
            hoverCursorGeometryDirty = true
            return
        }
        hoverCursorGeometryDirty = false
        lastCursorGeometryRebuildTime = CACurrentMediaTime()

        guard isPointerInside,
              window?.isKeyWindow == true,
              window?.attachedSheet == nil,
              bounds.contains(lastHoverPointView),
              !isSpaceHeld,
              !isRHeld,
              !model.radialMenu.isOpen else {
            setHoverCursorVisible(false)
            return
        }
        switch interactionMode {
        case .panning, .rotating, .radialGesture:
            setHoverCursorVisible(false)
            return
        case .idle, .painting, .adjustingBrush:
            break
        }

        let cursorStyle = model.cursorStyle
        let tool = model.selectedTool
        let stylusEraser = model.stylusEraserActive

        var radiusMajor: Double = 3.0
        var radiusMinor: Double = 3.0
        var contourOuterRadiusPt: CGFloat = 0.0
        var screenAngleAppKit: CGFloat = 0.0

        if cursorStyle != .fineDot {
            let scale = model.camera.effectiveScreenScale(
                viewSize: bounds.size,
                canvasSize: model.activeCanvasSize
            )
            let baseRadiusPt = max(Double(model.brushSize) * 0.5 * scale, 2.5)
            let tiltFactor = max(0.0, min(1.0, 1.0 - Double(lastStylusAltitude) / (Double.pi * 0.5)))
            let toolAspect = tool.cursorBaseAspect
            radiusMajor = baseRadiusPt * (1.0 + 0.45 * tiltFactor) * sqrt(toolAspect)
            radiusMinor = max(baseRadiusPt * max(1.0 - 0.18 * tiltFactor, 0.4) / sqrt(toolAspect), 1.8)
            contourOuterRadiusPt = CGFloat(max(radiusMajor, baseRadiusPt))
            screenAngleAppKit = CGFloat(-lastStylusScreenAzimuth)
        }

        // Live Water & Pigment Reservoir Micro-Arcs (wet watercolor/gouache/ink tools only;
        // hidden cleanly for dry graphite/charcoal/eraser, absorbent sponge, and fineDot style).
        let showWetReservoirArcs = cursorStyle != .fineDot
            && !stylusEraser
            && tool.medium == .watercolor
            && tool != .absorbentSponge

        let liveTelemetry = model.latestTelemetry
        let waterFrac: CGFloat = showWetReservoirArcs
            ? CGFloat(min(max(liveTelemetry.brushWaterRemaining, 0.0), 1.0))
            : 0.0
        let showPigmentArc = showWetReservoirArcs && tool.usesPigmentLoad && !model.activeRecipe.isCleanWater
        let pigmentFrac: CGFloat = showPigmentArc
            ? CGFloat(min(max(liveTelemetry.brushPigmentRemaining, 0.0), 1.0))
            : 0.0

        let swatchRQ = showPigmentArc ? Int((liveTelemetry.activeRecipeR * 255.0).rounded()) : 0
        let swatchGQ = showPigmentArc ? Int((liveTelemetry.activeRecipeG * 255.0).rounded()) : 0
        let swatchBQ = showPigmentArc ? Int((liveTelemetry.activeRecipeB * 255.0).rounded()) : 0

        let visualKey = HoverCursorVisualKey(
            cursorStyle: cursorStyle,
            majorQ: Int((radiusMajor * 4.0).rounded()),
            minorQ: Int((radiusMinor * 4.0).rounded()),
            angleQ: Int((Double(screenAngleAppKit) * 180.0 / .pi).rounded()),
            tool: tool,
            stylusEraser: stylusEraser,
            showWetArcs: showWetReservoirArcs,
            waterQ: Int((waterFrac * 100.0).rounded()),
            pigmentQ: Int((pigmentFrac * 100.0).rounded()),
            swatchRQ: swatchRQ,
            swatchGQ: swatchGQ,
            swatchBQ: swatchBQ
        )

        let pos = lastHoverPointView

        // Zero-allocation fast path when only pointer `(x, y)` changed (99%+ of 240 Hz hover/drag events).
        if visualKey == lastCursorVisualKey {
            updateHoverCursorPositionFast(pos)
            return
        }

        lastCursorVisualKey = visualKey

        // Build `(0, 0)`-centered paths so subsequent movement only updates `.position`.
        let path: CGPath
        if cursorStyle == .fineDot {
            let dotRadius: CGFloat = 3.0
            let dotRect = CGRect(
                x: -dotRadius,
                y: -dotRadius,
                width: dotRadius * 2.0,
                height: dotRadius * 2.0
            )
            path = CGPath(ellipseIn: dotRect, transform: nil)
        } else {
            var transform = CGAffineTransform(rotationAngle: screenAngleAppKit)
            let rect = CGRect(
                x: -radiusMajor,
                y: -radiusMinor,
                width: radiusMajor * 2.0,
                height: radiusMinor * 2.0
            )
            path = CGPath(ellipseIn: rect, transform: &transform)
        }

        var waterPath: CGPath? = nil
        var waterOpacity: Float = 0.0
        var pigmentPath: CGPath? = nil
        var pigmentOpacity: Float = 0.0
        var pigmentCGColor: CGColor? = nil

        if showWetReservoirArcs {
            let arcRadius = max(contourOuterRadiusPt, 5.5) + 3.5
            let maxArcSpan: CGFloat = 130.0 * .pi / 180.0

            // Left / Top-Left cerulean water reservoir micro-arc (Y-up AppKit coordinates: 102° -> 232° CCW)
            if waterFrac >= 0.02 {
                let startAngle: CGFloat = 102.0 * .pi / 180.0
                let endAngle = startAngle + maxArcSpan * waterFrac
                let mutable = CGMutablePath()
                mutable.addArc(
                    center: .zero,
                    radius: arcRadius,
                    startAngle: startAngle,
                    endAngle: endAngle,
                    clockwise: false
                )
                waterPath = mutable
                waterOpacity = Float(0.28 + 0.72 * waterFrac)
            }

            // Right / Top-Right active-pigment reservoir micro-arc (78° -> -52° CW)
            if showPigmentArc && pigmentFrac >= 0.02 {
                let startAngle: CGFloat = 78.0 * .pi / 180.0
                let endAngle = startAngle - maxArcSpan * pigmentFrac
                let mutable = CGMutablePath()
                mutable.addArc(
                    center: .zero,
                    radius: arcRadius,
                    startAngle: startAngle,
                    endAngle: endAngle,
                    clockwise: true
                )
                pigmentPath = mutable
                pigmentOpacity = Float(0.28 + 0.72 * pigmentFrac)
                pigmentCGColor = (
                    NSColor(model.activeSwatchColor).usingColorSpace(.displayP3)
                        ?? NSColor(model.activeSwatchColor)
                ).cgColor
            }
        }

        hasVisibleWaterArc = waterPath != nil
        hasVisiblePigmentArc = pigmentPath != nil && pigmentCGColor != nil

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorShadowLayer.position = pos
        cursorRingLayer.position = pos
        cursorShadowLayer.path = path
        cursorRingLayer.path = path
        if tool.isMasking {
            // Latex reserve tools: warm yellow ring, dashed while lifting the mask.
            cursorRingLayer.lineDashPattern = (stylusEraser || tool == .maskRemover) ? [4, 3] : nil
            cursorRingLayer.strokeColor = Self.maskingRingCGColor
        } else if stylusEraser || tool == .absorbentSponge || tool == .kneadedEraser {
            cursorRingLayer.lineDashPattern = [4, 3]
            cursorRingLayer.strokeColor = Self.eraserRingCGColor
        } else if tool == .waterBrush {
            cursorRingLayer.lineDashPattern = nil
            cursorRingLayer.strokeColor = Self.waterRingCGColor
        } else if tool.isGraphite {
            cursorRingLayer.lineDashPattern = nil
            cursorRingLayer.strokeColor = Self.graphiteRingCGColor
        } else {
            cursorRingLayer.lineDashPattern = nil
            cursorRingLayer.strokeColor = Self.defaultRingCGColor
        }
        cursorShadowLayer.isHidden = false
        cursorRingLayer.isHidden = false

        if let waterPath {
            waterArcShadowLayer.position = pos
            waterArcShadowLayer.path = waterPath
            waterArcShadowLayer.opacity = waterOpacity
            waterArcShadowLayer.isHidden = false
            waterArcLayer.position = pos
            waterArcLayer.path = waterPath
            waterArcLayer.opacity = waterOpacity
            waterArcLayer.isHidden = false
        } else {
            waterArcShadowLayer.isHidden = true
            waterArcLayer.isHidden = true
        }

        if let pigmentPath, let pigmentCGColor {
            pigmentArcShadowLayer.position = pos
            pigmentArcShadowLayer.path = pigmentPath
            pigmentArcShadowLayer.opacity = pigmentOpacity
            pigmentArcShadowLayer.isHidden = false
            pigmentArcLayer.position = pos
            pigmentArcLayer.path = pigmentPath
            pigmentArcLayer.strokeColor = pigmentCGColor
            pigmentArcLayer.opacity = pigmentOpacity
            pigmentArcLayer.isHidden = false
        } else {
            pigmentArcShadowLayer.isHidden = true
            pigmentArcLayer.isHidden = true
        }
        CATransaction.commit()
    }

    // MARK: - AppKit Mouse, Tablet & Sidecar Events

    override func mouseEntered(with event: NSEvent) {
        guard isUnobstructedCanvasPoint(windowLocation: event.locationInWindow, forceFresh: true) else {
            isPointerInside = false
            setHoverCursorVisible(false)
            return
        }
        isPointerInside = true
        let pt = convert(event.locationInWindow, from: nil)
        updateHoverCursor(viewPointAppKit: pt)
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        invalidateHitTestCache()
        setHoverCursorVisible(false)
    }

    override func mouseMoved(with event: NSEvent) {
        if event.subtype == .tabletProximity {
            handleTabletProximityEvent(event)
        } else if event.subtype == .tabletPoint {
            let tilt = normalizedTilt(from: event)
            lastStylusAltitude = tilt.altitude
            lastStylusScreenAzimuth = tilt.screenAzimuth
            lastStylusBarrelRotation = normalizedBarrelRotation(from: event)
        }
        guard isUnobstructedCanvasPoint(windowLocation: event.locationInWindow) else {
            isPointerInside = false
            setHoverCursorVisible(false)
            return
        }
        isPointerInside = true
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
        if case .painting(let pointerKind) = interactionMode {
            isPointerInside = bounds.contains(pt)
            updateHoverCursor(viewPointAppKit: pt)
            let sample = buildStrokeSample(from: event, phase: .move, pointerKind: pointerKind)
            publishLiveStylusPressure(sample.pressure)
            enqueueIfNotDuplicate(sample)
        } else if isUnobstructedCanvasPoint(windowLocation: event.locationInWindow) {
            isPointerInside = true
            updateHoverCursor(viewPointAppKit: pt)
        } else {
            isPointerInside = false
            setHoverCursorVisible(false)
        }
    }

    /// Apple Pencil double-tap via Sidecar toggles active brush <-> Water Brush.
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

        // Hold `I` + click -> Physical Sampling on canvas
        if isIHeld {
            performPhysicalSample(atScreenYDown: screenYDown)
            return
        }

        // Spring-loaded `Espacio` + drag -> Pan
        if isSpaceHeld {
            interactionMode = .panning(lastScreenYDown: screenYDown)
            NSCursor.closedHand.set()
            setHoverCursorVisible(false)
            return
        }

        // Spring-loaded `R` + drag -> Rotate around the safe desk center
        if isRHeld {
            let center = model.camera.safeCenter(in: bounds.size)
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

        // Spring-loaded `Option` + drag -> Live Brush Size (horizontal) & Water (vertical)
        if event.modifierFlags.contains(.option) {
            model.brushSettings.isInteractiveBrushAdjustmentActive = true
            interactionMode = .adjustingBrush(
                anchorYDown: screenYDown,
                startSize: model.brushSize,
                startWater: model.brushWater
            )
            model.optionDragHUD = OptionDragHUDState(
                locationYDown: screenYDown,
                sizePx: model.brushSize,
                water: model.brushWater,
                showWater: model.selectedTool.usesWater
            )
            let pt = convert(event.locationInWindow, from: nil)
            updateHoverCursor(viewPointAppKit: pt)
            return
        }

        // While a file or engine operation holds the engine (save, open, export, drying, merge),
        // the sheet is paused: refuse new strokes so no input is buffered against a frozen canvas.
        if model.engineBridge.isPerformingBackgroundIO || model.isFileOperationInProgress {
            NSSound.beep()
            return
        }

        // Auto-collapse unpinned physical palette, radial menu & transient top-bar popovers when brush touches paper
        model.dismissTransientPopoversForStroke()
        model.handleCanvasTouchDown()

        let pointerKind = resolvePointerKind(for: event)
        interactionMode = .painting(pointerKind: pointerKind)
        setMouseCoalescingDisabled(true)
        setActivelyPainting(true)

        let sample = buildStrokeSample(from: event, phase: .down, pointerKind: pointerKind)
        if model.isBrushDynamicsPopoverOpen {
            publishLiveStylusPressure(sample.pressure, force: true)
        }
        enqueueIfNotDuplicate(sample)

        let pt = convert(event.locationInWindow, from: nil)
        isPointerInside = bounds.contains(pt)
        updateHoverCursor(viewPointAppKit: pt)
    }

    override func mouseDragged(with event: NSEvent) {
        let screenYDown = viewPointYDown(from: event)

        switch interactionMode {
        case .idle, .radialGesture:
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

        case .adjustingBrush(let anchor, let startSize, let startWater):
            let dx = Float(screenYDown.x - anchor.x)
            let dy = Float(anchor.y - screenYDown.y) // Drag up = more water
            let scaleFactor = exp(dx * 0.0085)
            let newSize = min(max(startSize * scaleFactor, model.selectedTool.minSize), model.selectedTool.maxSize)
            model.brushSize = newSize
            if model.selectedTool.usesWater {
                let newWater = min(max(startWater + dy * 0.0045, 0.0), 1.0)
                model.brushWater = newWater
            }
            model.optionDragHUD = OptionDragHUDState(
                locationYDown: anchor,
                sizePx: model.brushSize,
                water: model.brushWater,
                showWater: model.selectedTool.usesWater
            )
            let anchorAppKit = CGPoint(x: anchor.x, y: bounds.height - anchor.y)
            updateHoverCursor(viewPointAppKit: anchorAppKit)

        case .painting(let pointerKind):
            let sample = buildStrokeSample(from: event, phase: .move, pointerKind: pointerKind)
            publishLiveStylusPressure(sample.pressure)
            enqueueIfNotDuplicate(sample)
            let pt = convert(event.locationInWindow, from: nil)
            isPointerInside = bounds.contains(pt)
            updateHoverCursor(viewPointAppKit: pt)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            interactionMode = .idle
            model.brushSettings.isInteractiveBrushAdjustmentActive = false
            model.optionDragHUD = nil
            publishLiveStylusPressure(0.0, force: true)
            setMouseCoalescingDisabled(false)
            setActivelyPainting(false)
            if isSpaceHeld {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
            let pt = convert(event.locationInWindow, from: nil)
            lastHoverPointView = pt
            isPointerInside = isUnobstructedCanvasPoint(windowLocation: event.locationInWindow, forceFresh: true)
            updateHoverCursorGeometry(forceImmediate: true)
        }

        if case .painting(let pointerKind) = interactionMode {
            let sample = buildStrokeSample(from: event, phase: .up, pointerKind: pointerKind)
            enqueueIfNotDuplicate(sample)
            model.markDocumentDirty()
        }
    }

    // MARK: - Stylus Barrel / Secondary Button -> Fixed 8-Sector Radial Quick Menu

    private func openRadialMenu(at screenYDown: CGPoint) {
        window?.makeFirstResponder(self)
        performCanvasAnimation(.spring(response: 0.18, dampingFraction: 0.84)) {
            model.openRadialMenu(at: screenYDown, in: bounds.size, isDragActive: true)
        }
        // Store the exact same clamped center for drag/flick hit-testing.
        interactionMode = .radialGesture(originYDown: model.radialMenu.centerYDown)
        setHoverCursorVisible(false)
    }

    private func trackRadialMenuDrag(to screenYDown: CGPoint) {
        guard case .radialGesture(let origin) = interactionMode else { return }
        var hovered = RadialMenuView.resolvePetalIndex(
            from: origin,
            pointer: screenYDown
        )
        if hovered == 0 && !model.canUndo {
            hovered = nil
        }
        if model.radialMenu.hoveredIndex != hovered {
            model.radialMenu.hoveredIndex = hovered
            if hovered != nil {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            }
        }
    }

    private func finishRadialMenuGesture(at screenYDown: CGPoint) {
        guard case .radialGesture(let origin) = interactionMode else { return }
        interactionMode = .idle

        switch RadialMenuState.resolveReleaseOutcome(from: origin, pointer: screenYDown) {
        case .selectSector(let picked):
            RadialMenuView.executeItem(at: picked, model: model)
            performCanvasAnimation(.easeOut(duration: 0.11)) {
                model.closeRadialMenu()
            }
            updateHoverCursorGeometry()

        case .cancelOutside:
            performCanvasAnimation(.easeOut(duration: 0.11)) {
                model.closeRadialMenu()
            }
            updateHoverCursorGeometry()

        case .keepOpenInCenter:
            // Released inside the center dead-zone without flicking: stay open in tap mode.
            model.radialMenu.isDragActive = false
            model.radialMenu.hoveredIndex = nil
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        openRadialMenu(at: viewPointYDown(from: event))
    }

    override func rightMouseDragged(with event: NSEvent) {
        trackRadialMenuDrag(to: viewPointYDown(from: event))
    }

    override func rightMouseUp(with event: NSEvent) {
        finishRadialMenuGesture(at: viewPointYDown(from: event))
    }

    override func otherMouseDown(with event: NSEvent) {
        openRadialMenu(at: viewPointYDown(from: event))
    }

    override func otherMouseDragged(with event: NSEvent) {
        trackRadialMenuDrag(to: viewPointYDown(from: event))
    }

    override func otherMouseUp(with event: NSEvent) {
        finishRadialMenuGesture(at: viewPointYDown(from: event))
    }

    // MARK: - Trackpad & Mouse Navigation Gestures

    override func scrollWheel(with event: NSEvent) {
        lastCameraGestureTimestamp = CACurrentMediaTime()
        let screenYDown = viewPointYDown(from: event)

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
        lastCameraGestureTimestamp = CACurrentMediaTime()
        let factor = exp(Double(event.magnification))
        let screenYDown = viewPointYDown(from: event)
        applyZoom(factor: factor, anchorScreenYDown: screenYDown)
    }

    override func rotate(with event: NSEvent) {
        lastCameraGestureTimestamp = CACurrentMediaTime()
        if event.phase == .began {
            gestureUnSnappedRotation = model.camera.rotationRad
            rotationSnapEngaged = abs(model.camera.rotationRad) < 1e-4
        }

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

    private func performPhysicalSample(atScreenYDown screenYDown: CGPoint) {
        let canvasPt = model.camera.screenToCanvas(
            screenPointYDown: screenYDown,
            viewSize: bounds.size,
            canvasSize: model.activeCanvasSize
        )
        let cw = model.activeCanvasSize.width
        let ch = model.activeCanvasSize.height
        let clamped = CGPoint(
            x: min(max(canvasPt.x, 0), max(cw - 1, 0)),
            y: min(max(canvasPt.y, 0), max(ch - 1, 0))
        )
        model.sampleCanvasPhysical(canvasPoint: clamped)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
    }

    // MARK: - Canvas-Focused Keyboard Shortcuts (Driven by ShortcutsCatalog; Zero Tab/Space Hijacking)

    private var isCanvasFirstResponderReady: Bool {
        guard let win = window,
              win.isKeyWindow,
              win.attachedSheet == nil,
              win.firstResponder === self,
              !(win.firstResponder is NSText),
              !model.isEditingTextField else {
            return false
        }
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        if handleEscapeDismissal() {
            return
        }
        super.cancelOperation(sender)
    }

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

    private func handleEscapeDismissal() -> Bool {
        if case .radialGesture = interactionMode {
            interactionMode = .idle
        }
        let dismissed = model.dismissActiveOverlayOnEscape()
        if dismissed {
            updateHoverCursorGeometry()
        }
        return dismissed
    }

    private func handleStudioKeyDown(_ event: NSEvent) -> Bool {
        guard isCanvasFirstResponderReady else { return false }

        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard let action = ShortcutsCatalog.canvasDispatch(
            forKeyCode: event.keyCode,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            hasModifierKeys: !modifiers.isEmpty
        ) else {
            return false
        }

        // Escape dismisses open overlays even if Brush Dynamics / popovers are open.
        if case .dismissOverlay = action {
            return handleEscapeDismissal()
        }

        // Never intercept Space or single-letter keys while any transient popover/control panel is active.
        guard !model.hasOpenTransientPopover else {
            return false
        }

        switch action {
        case .dismissOverlay:
            return handleEscapeDismissal()

        case .panCanvasHold:
            if !isSpaceHeld {
                isSpaceHeld = true
                if case .idle = interactionMode {
                    NSCursor.openHand.set()
                    setHoverCursorVisible(false)
                }
            }
            return true

        case .rotateCanvasHold:
            if !isRHeld {
                isRHeld = true
                if case .idle = interactionMode {
                    NSCursor.crosshair.set()
                    setHoverCursorVisible(false)
                }
            }
            return true

        case .sampleCanvasPhysical:
            if !event.isARepeat {
                isIHeld = true
                if isPointerInside {
                    performPhysicalSample(atScreenYDown: currentHoverYDown())
                }
            }
            return true

        case .toggleBrushGallery:
            if !event.isARepeat {
                model.toggleBrushGallery()
            }
            return true

        case .togglePalette:
            if !event.isARepeat {
                model.togglePalette()
            }
            return true

        case .selectFavoriteTool(let digit):
            if !event.isARepeat {
                let favorites = model.favoriteTools
                let index = digit - 1
                if index >= 0 && index < favorites.count {
                    model.selectTool(favorites[index])
                    updateHoverCursorGeometry()
                }
            }
            return true

        case .dryInstantly:
            if !event.isARepeat {
                model.dryInstantly()
            }
            return true

        case .rinseBrush:
            if !event.isARepeat {
                model.rinseBrush()
                updateHoverCursorGeometry()
            }
            return true

        case .toggleFlipX:
            if !event.isARepeat {
                model.toggleFlipX()
            }
            return true

        case .fitToWindow:
            if !event.isARepeat {
                model.resetCamera()
            }
            return true

        case .decreaseBrushSize:
            model.adjustBrushSize(byMultiplier: 1.0 / 1.15)
            return true

        case .increaseBrushSize:
            model.adjustBrushSize(byMultiplier: 1.15)
            return true
        }
    }

    private func handleStudioKeyUp(_ event: NSEvent) -> Bool {
        guard let release = ShortcutsCatalog.canvasReleaseDispatch(
            forKeyCode: event.keyCode,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers
        ) else {
            return false
        }

        switch release {
        case .panCanvasHold:
            guard isSpaceHeld else { return false }
            isSpaceHeld = false
            if case .idle = interactionMode {
                NSCursor.arrow.set()
                updateHoverCursorGeometry()
            }
            return true

        case .rotateCanvasHold:
            guard isRHeld else { return false }
            isRHeld = false
            if case .idle = interactionMode {
                NSCursor.arrow.set()
                updateHoverCursorGeometry()
            }
            return true

        case .sampleCanvasPhysical:
            guard isIHeld else { return false }
            isIHeld = false
            return true

        default:
            return false
        }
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
