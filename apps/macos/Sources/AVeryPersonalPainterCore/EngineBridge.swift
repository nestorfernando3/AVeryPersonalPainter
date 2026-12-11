import CAvppEngine
import CoreGraphics
import Foundation
import QuartzCore
import os

private let engineLogger = Logger(
    subsystem: "org.averypersonalpainter.AVeryPersonalPainter",
    category: "EngineBridge"
)

/// Non-isolated lifetime owner so `engine_destroy` runs deterministically even if
/// `EngineBridge` is deallocated without an explicit `shutdown()` call, while keeping
/// the backing `CAMetalLayer` strongly retained until after `engine_destroy` finishes.
private final class EngineHandleBox {
    var raw: OpaquePointer?
    private var retainedMetalLayer: CAMetalLayer?

    init(raw: OpaquePointer, metalLayer: CAMetalLayer) {
        self.raw = raw
        self.retainedMetalLayer = metalLayer
    }

    func destroyNow() {
        if let ptr = raw {
            raw = nil
            engine_destroy(ptr)
        }
        retainedMetalLayer = nil
    }

    deinit {
        if let ptr = raw {
            engine_destroy(ptr)
        }
        retainedMetalLayer = nil
    }
}

/// Preallocated 1024-entry contiguous circular buffer for zero-allocation stroke sample ingestion.
public final class StrokeSampleRingBuffer {
    public static let capacity: Int = 1024

    private let storage: UnsafeMutableBufferPointer<StrokeSampleC>
    private var head: Int = 0
    private var count: Int = 0

    public init() {
        let ptr = UnsafeMutablePointer<StrokeSampleC>.allocate(capacity: Self.capacity)
        storage = UnsafeMutableBufferPointer(start: ptr, count: Self.capacity)
    }

    deinit {
        storage.baseAddress?.deallocate()
    }

    public var bufferedCount: Int { count }
    public var isEmpty: Bool { count == 0 }
    public var isFull: Bool { count == Self.capacity }

    public func append(_ sample: StrokeSampleC) {
        let writeIndex = (head + count) % Self.capacity
        storage[writeIndex] = sample
        if count == Self.capacity {
            head = (head + 1) % Self.capacity
        } else {
            count += 1
        }
    }

    public func clear() {
        head = 0
        count = 0
    }

    /// Drains all buffered samples in at most two contiguous zero-copy slices.
    public func drain(into consumer: (UnsafePointer<StrokeSampleC>, Int) -> Void) {
        guard count > 0, let base = storage.baseAddress else { return }
        let firstCount = min(count, Self.capacity - head)
        consumer(base.advanced(by: head), firstCount)

        let secondCount = count - firstCount
        if secondCount > 0 {
            consumer(base, secondCount)
        }
        head = 0
        count = 0
    }
}

/// Clean `@MainActor` Swift 6 wrapper around the opaque Rust `AvppEngine` handle.
@MainActor
public final class EngineBridge {
    private var handleBox: EngineHandleBox?
    private let sampleRing = StrokeSampleRingBuffer()
    private nonisolated static let sharedDisplayP3ColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    /// Invoked whenever any engine mutation invalidates the visible Metal canvas so
    /// `CanvasNSView` wakes its demand-driven `CADisplayLink` immediately.
    public var onCanvasNeedsRedraw: (() -> Void)?

    public var hasQueuedStrokeSamples: Bool {
        !sampleRing.isEmpty
    }

    public static var mixingTrayDimension: Int {
        Int(max(engine_mixing_tray_size(), 64))
    }

    public static func mixingTrayBrushRadiusNorm(
        pressure: Float,
        mode: MixingTrayModeChoice
    ) -> Float {
        engine_mixing_tray_brush_radius_norm(pressure, mode.ffiValue)
    }

    public init() {}

    public var isAttached: Bool {
        handleBox?.raw != nil
    }

    @discardableResult
    public func attach(
        metalLayer: CAMetalLayer,
        surfaceWidth: UInt32,
        surfaceHeight: UInt32,
        scaleFactor: Float,
        canvasPreset: CanvasPresetChoice
    ) -> Bool {
        shutdown()
        let layerPtr = Unmanaged.passUnretained(metalLayer).toOpaque()
        guard let raw = engine_create_metal(
            layerPtr,
            max(surfaceWidth, 1),
            max(surfaceHeight, 1),
            max(scaleFactor, 1.0),
            canvasPreset.ffiValue
        ) else {
            engineLogger.error("engine_create_metal returned null for \(surfaceWidth, privacy: .public)x\(surfaceHeight, privacy: .public)")
            return false
        }
        handleBox = EngineHandleBox(raw: raw, metalLayer: metalLayer)
        engineLogger.info("Attached Rust watercolor engine (\(surfaceWidth, privacy: .public)x\(surfaceHeight, privacy: .public) @ \(scaleFactor, privacy: .public)x)")
        return true
    }

    public func shutdown() {
        sampleRing.clear()
        handleBox?.destroyNow()
        handleBox = nil
    }

    // MARK: - Surface & Viewport

    public func resizeSurface(width: UInt32, height: UInt32, scaleFactor: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_resize_surface(handle, max(width, 1), max(height, 1), max(scaleFactor, 1.0))
        onCanvasNeedsRedraw?()
    }

    public func setCanvasPreset(_ preset: CanvasPresetChoice) {
        guard let handle = handleBox?.raw else { return }
        sampleRing.clear()
        engine_set_canvas_preset(handle, preset.ffiValue)
        onCanvasNeedsRedraw?()
    }

    public func setViewport(_ camera: ViewportCamera) {
        guard let handle = handleBox?.raw else { return }
        engine_set_viewport(handle, camera.ffiState)
        onCanvasNeedsRedraw?()
    }

    public func setViewportSafeInsets(_ insets: ViewportSafeInsetsModel) {
        guard let handle = handleBox?.raw else { return }
        engine_set_viewport_safe_insets(handle, insets.ffiValue)
        onCanvasNeedsRedraw?()
    }

    public func setBrushDynamics(_ dynamics: BrushDynamicsModel) {
        guard let handle = handleBox?.raw else { return }
        engine_set_brush_dynamics(handle, dynamics.ffiValue)
    }

    public func brushDynamics() -> BrushDynamicsModel {
        guard let handle = handleBox?.raw else { return .default }
        return BrushDynamicsModel(cValue: engine_get_brush_dynamics(handle))
    }

    public func depositPigmentOnTray(
        slot: UInt32,
        x: Float,
        y: Float,
        water: Float,
        load: Float
    ) {
        guard let handle = handleBox?.raw else { return }
        engine_deposit_pigment_on_tray(handle, slot, x, y, water, load)
    }

    public func setStudioTheme(_ theme: StudioThemeChoice) {
        guard let handle = handleBox?.raw else { return }
        engine_set_studio_theme(handle, theme.ffiValue)
        onCanvasNeedsRedraw?()
    }

    public func setRenderMode(moistureMap: Bool) {
        guard let handle = handleBox?.raw else { return }
        let mode = moistureMap
            ? UInt32(AvppRenderMode_MoistureMap.rawValue)
            : UInt32(AvppRenderMode_StudioPaper.rawValue)
        engine_set_render_mode(handle, mode)
        onCanvasNeedsRedraw?()
    }

    // MARK: - Tools, Pigments & Recipes

    public func setTool(_ tool: ToolChoice) {
        guard let handle = handleBox?.raw else { return }
        engine_set_tool(handle, tool.ffiValue)
    }

    public func setPigmentIndex(_ index: UInt32) {
        guard let handle = handleBox?.raw else { return }
        engine_set_pigment(handle, index)
    }

    public func setPigmentRecipe(_ recipe: PigmentRecipeModel) {
        guard let handle = handleBox?.raw else { return }
        engine_set_pigment_recipe(handle, recipe.ffiValue)
    }

    public func activePigmentRecipe() -> PigmentRecipeModel {
        guard let handle = handleBox?.raw else { return .single(slot: 0, water: 0.65, load: 0.72) }
        return PigmentRecipeModel(cValue: engine_get_pigment_recipe(handle))
    }

    @discardableResult
    public func setCustomPigment(
        slot: UInt32,
        r: Float,
        g: Float,
        b: Float,
        opacity: CustomOpacityChoice,
        name: String
    ) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        let ok = name.withCString { cStr in
            engine_set_custom_pigment(handle, slot, r, g, b, opacity.ffiValue, cStr)
        }
        if ok { onCanvasNeedsRedraw?() }
        return ok
    }

    public func rinseBrush() {
        guard let handle = handleBox?.raw else { return }
        engine_rinse_brush(handle)
    }

    public func setBrushSize(_ sizePx: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_brush_size(handle, sizePx)
    }

    public func setBrushWater(_ water: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_brush_water(handle, water)
    }

    public func setBrushLoad(_ load: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_brush_load(handle, load)
    }

    // MARK: - Input Curves, Support & Physics

    public func setStabilization(_ mode: StabilizationChoice) {
        guard let handle = handleBox?.raw else { return }
        engine_set_stabilization(handle, mode.ffiValue)
    }

    public func setPressurePreset(_ preset: PressurePresetChoice) {
        guard let handle = handleBox?.raw else { return }
        engine_set_pressure_preset(handle, preset.ffiValue)
    }

    public func setPressureSpline(_ spline: PressureSplineState) {
        guard let handle = handleBox?.raw else { return }
        engine_set_pressure_spline(
            handle,
            spline.p1x,
            spline.p1y,
            spline.p2x,
            spline.p2y,
            spline.deadzone
        )
    }

    public func setSupport(kind: SupportKindChoice, warmth: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_support(handle, kind.ffiValue, warmth)
        onCanvasNeedsRedraw?()
    }

    public func supportKind() -> SupportKindChoice {
        guard let handle = handleBox?.raw else { return .coldPress }
        return SupportKindChoice(ffiRawValue: engine_get_support_kind(handle))
    }

    public func supportWarmth() -> Float {
        guard let handle = handleBox?.raw else { return 0.35 }
        return engine_get_support_warmth(handle)
    }

    public func setGravity(x: Float, y: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_gravity(handle, x, y)
        onCanvasNeedsRedraw?()
    }

    public func setDryingPaused(_ paused: Bool) {
        guard let handle = handleBox?.raw else { return }
        engine_set_drying_paused(handle, paused)
        onCanvasNeedsRedraw?()
    }

    public func setDryingSpeed(_ speed: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_drying_speed(handle, speed)
        onCanvasNeedsRedraw?()
    }

    // MARK: - Stroke Samples & Canvas Actions

    public func enqueueStrokeSample(_ sample: StrokeSampleC) {
        if sampleRing.isFull {
            drainStrokeSamples()
        }
        sampleRing.append(sample)
        onCanvasNeedsRedraw?()
    }

    public func drainStrokeSamples() {
        guard let handle = handleBox?.raw else {
            sampleRing.clear()
            return
        }
        sampleRing.drain { ptr, count in
            engine_push_stroke_samples(handle, ptr, UInt(count))
        }
    }

    public func wetEntireSupport(amount: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_wet_entire_support(handle, amount)
        onCanvasNeedsRedraw?()
    }

    public func dryInstantly() {
        guard let handle = handleBox?.raw else { return }
        engine_dry_instantly(handle)
        onCanvasNeedsRedraw?()
    }

    public func clearCanvas() {
        guard let handle = handleBox?.raw else { return }
        sampleRing.clear()
        engine_clear_canvas(handle)
        onCanvasNeedsRedraw?()
    }

    // MARK: - Layers

    public func layerCount() -> UInt32 {
        guard let handle = handleBox?.raw else { return 0 }
        return engine_layer_count(handle)
    }

    public func activeLayerIndex() -> UInt32 {
        guard let handle = handleBox?.raw else { return 0 }
        return engine_active_layer_index(handle)
    }

    public func layerInfo(at index: UInt32) -> LayerItem? {
        guard let handle = handleBox?.raw else { return nil }
        let c = engine_get_layer_info(handle, index)
        return LayerItem(index: Int(index), cValue: c)
    }

    @discardableResult
    public func addLayer(name: String) -> UInt32 {
        guard let handle = handleBox?.raw else { return UInt32.max }
        let idx = name.withCString { cStr in
            engine_add_layer(handle, cStr)
        }
        onCanvasNeedsRedraw?()
        return idx
    }

    @discardableResult
    public func duplicateLayer(at index: UInt32) -> Int32 {
        guard let handle = handleBox?.raw else { return -1 }
        let idx = engine_duplicate_layer(handle, index)
        if idx >= 0 { onCanvasNeedsRedraw?() }
        return idx
    }

    @discardableResult
    public func deleteLayer(at index: UInt32) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        let ok = engine_delete_layer(handle, index)
        if ok { onCanvasNeedsRedraw?() }
        return ok
    }

    @discardableResult
    public func selectLayer(at index: UInt32) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        let ok = engine_select_layer(handle, index)
        if ok { onCanvasNeedsRedraw?() }
        return ok
    }

    @discardableResult
    public func moveLayer(from: UInt32, to: UInt32) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        let ok = engine_move_layer(handle, from, to)
        if ok { onCanvasNeedsRedraw?() }
        return ok
    }

    public func setLayerVisibility(at index: UInt32, visible: Bool) {
        guard let handle = handleBox?.raw else { return }
        engine_set_layer_visibility(handle, index, visible)
        onCanvasNeedsRedraw?()
    }

    public func setLayerOpacity(at index: UInt32, opacity: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_layer_opacity(handle, index, opacity)
        onCanvasNeedsRedraw?()
    }

    public func setLayerLocked(at index: UInt32, locked: Bool) {
        guard let handle = handleBox?.raw else { return }
        engine_set_layer_locked(handle, index, locked)
    }

    @discardableResult
    public func setLayerBlendMode(at index: UInt32, mode: LayerBlendModeChoice) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        let ok = engine_set_layer_blend_mode(handle, index, mode.ffiValue)
        if ok { onCanvasNeedsRedraw?() }
        return ok
    }

    public func renameLayer(at index: UInt32, name: String) {
        guard let handle = handleBox?.raw else { return }
        name.withCString { cStr in
            engine_rename_layer(handle, index, cStr)
        }
    }

    @discardableResult
    public func mergeLayerDown(at index: UInt32) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        let ok = engine_merge_layer_down(handle, index)
        if ok { onCanvasNeedsRedraw?() }
        return ok
    }

    // MARK: - Mixing Tray, Brush Previews & Physical Sampling

    public func strokeMixingTray(
        x: Float,
        y: Float,
        prevX: Float,
        prevY: Float,
        pressure: Float,
        isStart: Bool,
        mode: MixingTrayModeChoice = .mixBrush
    ) {
        guard let handle = handleBox?.raw else { return }
        engine_stroke_mixing_tray_mode(
            handle,
            x,
            y,
            prevX,
            prevY,
            pressure,
            isStart,
            mode.ffiValue
        )
    }

    public func commitMixingTrayStroke() {
        guard let handle = handleBox?.raw else { return }
        engine_commit_mixing_tray_stroke(handle)
    }

    public nonisolated static func mixingTrayWellCenters() -> [(Float, Float)] {
        var coords = [Float](repeating: 0.0, count: 16)
        let count = Int(
            coords.withUnsafeMutableBufferPointer { buf in
                engine_mixing_tray_well_centers(buf.baseAddress, 8)
            }
        )
        guard count > 0 else { return [] }
        return (0..<count).map { i in (coords[i * 2], coords[i * 2 + 1]) }
    }

    public nonisolated static func snapMixingTrayPoint(
        x: Float,
        y: Float
    ) -> (x: Float, y: Float, wellID: UInt32) {
        var sx = x
        var sy = y
        let wellID = engine_mixing_tray_snap_point(x, y, &sx, &sy)
        return (sx, sy, wellID)
    }

    public func renderBrushPreviewRGBA8(
        tool: ToolChoice,
        width: Int = 420,
        height: Int = 96
    ) -> (data: Data, width: Int, height: Int)? {
        guard let handle = handleBox?.raw else { return nil }
        let clampedWidth = min(max(width, 64), 512)
        let clampedHeight = min(max(height, 24), 256)
        let byteCount = clampedWidth * clampedHeight * 4
        var buffer = Data(count: byteCount)

        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            return engine_render_brush_preview_rgba8(
                handle,
                tool.ffiValue,
                UInt32(clampedWidth),
                UInt32(clampedHeight),
                base,
                UInt(raw.count)
            )
        }
        guard ok else { return nil }
        return (buffer, clampedWidth, clampedHeight)
    }

    public nonisolated static func makeDisplayP3Image(
        rgba8Data: Data,
        width: Int,
        height: Int
    ) -> CGImage? {
        guard width > 0, height > 0, rgba8Data.count >= width * height * 4 else { return nil }
        guard let provider = CGDataProvider(data: rgba8Data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: sharedDisplayP3ColorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    public func renderBrushPreview(
        tool: ToolChoice,
        width: Int = 420,
        height: Int = 96
    ) -> CGImage? {
        guard let rendered = renderBrushPreviewRGBA8(tool: tool, width: width, height: height) else {
            return nil
        }
        return Self.makeDisplayP3Image(
            rgba8Data: rendered.data,
            width: rendered.width,
            height: rendered.height
        )
    }

    public func sampleMixingTray(x: Float, y: Float) -> PigmentRecipeModel {
        guard let handle = handleBox?.raw else { return .cleanWater() }
        return PigmentRecipeModel(cValue: engine_sample_mixing_tray(handle, x, y))
    }

    public func clearMixingTray() {
        guard let handle = handleBox?.raw else { return }
        engine_clear_mixing_tray(handle)
    }

    public func renderMixingTrayImage() -> CGImage? {
        guard let handle = handleBox?.raw else { return nil }
        let dim = Self.mixingTrayDimension
        let expectedBytes = dim * dim * 4
        // Write FFI pixels directly into a single `Data` owned by the `CGDataProvider`
        // (eliminates the previous 1.8 MB scratch-to-copy `Data` duplication every frame).
        var pixelData = Data(count: expectedBytes)
        let ok = pixelData.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            return engine_render_mixing_tray_rgba8(handle, base, UInt(raw.count))
        }
        guard ok else { return nil }

        guard let provider = CGDataProvider(data: pixelData as CFData) else { return nil }
        return CGImage(
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: dim * 4,
            space: Self.sharedDisplayP3ColorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    public func sampleCanvasPhysical(x: Float, y: Float) -> SampledRecipeResultModel {
        guard let handle = handleBox?.raw else {
            return SampledRecipeResultModel(cValue: AvppSampledRecipeC())
        }
        return SampledRecipeResultModel(cValue: engine_sample_canvas_physical(handle, x, y))
    }

    // MARK: - Undo / Redo & Documents

    @discardableResult
    public func undo() -> Bool {
        guard let handle = handleBox?.raw else { return false }
        let ok = engine_undo(handle)
        if ok { onCanvasNeedsRedraw?() }
        return ok
    }

    @discardableResult
    public func redo() -> Bool {
        guard let handle = handleBox?.raw else { return false }
        let ok = engine_redo(handle)
        if ok { onCanvasNeedsRedraw?() }
        return ok
    }

    public func newDocument(preset: CanvasPresetChoice, support: SupportKindChoice, warmth: Float) {
        guard let handle = handleBox?.raw else { return }
        sampleRing.clear()
        engine_new_document(handle, preset.ffiValue, support.ffiValue, warmth)
        onCanvasNeedsRedraw?()
    }

    @discardableResult
    public func saveAvpp(path: String) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        return path.withCString { cStr in
            engine_save_avpp(handle, cStr)
        }
    }

    @discardableResult
    public func loadAvpp(path: String) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        sampleRing.clear()
        let ok = path.withCString { cStr in
            engine_load_avpp(handle, cStr)
        }
        if ok { onCanvasNeedsRedraw?() }
        return ok
    }

    @discardableResult
    public func exportImage(path: String, format: ExportFormatChoice) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        return path.withCString { cStr in
            engine_export_image(handle, cStr, format.ffiValue)
        }
    }

    // MARK: - Frame Loop & Telemetry

    @discardableResult
    public func tickAndRender(dtSec: Float) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        drainStrokeSamples()
        return engine_tick_and_render(handle, dtSec)
    }

    public func pollTelemetry() -> TelemetrySnapshot {
        guard let handle = handleBox?.raw else { return TelemetrySnapshot() }
        return TelemetrySnapshot(cValue: engine_get_telemetry(handle))
    }
}
