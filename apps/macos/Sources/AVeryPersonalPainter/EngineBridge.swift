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
/// `EngineBridge` is deallocated without an explicit `shutdown()` call.
private final class EngineHandleBox {
    var raw: OpaquePointer?

    init(raw: OpaquePointer) {
        self.raw = raw
    }

    func destroyNow() {
        if let ptr = raw {
            raw = nil
            engine_destroy(ptr)
        }
    }

    deinit {
        if let ptr = raw {
            engine_destroy(ptr)
        }
    }
}

/// Preallocated 1024-entry contiguous circular buffer for zero-allocation stroke sample ingestion.
private final class StrokeSampleRingBuffer {
    static let capacity: Int = 1024

    private let storage: UnsafeMutableBufferPointer<StrokeSampleC>
    private var head: Int = 0
    private var count: Int = 0

    init() {
        let ptr = UnsafeMutablePointer<StrokeSampleC>.allocate(capacity: Self.capacity)
        storage = UnsafeMutableBufferPointer(start: ptr, count: Self.capacity)
    }

    deinit {
        storage.baseAddress?.deallocate()
    }

    var isEmpty: Bool { count == 0 }
    var isFull: Bool { count == Self.capacity }

    func append(_ sample: StrokeSampleC) {
        let writeIndex = (head + count) % Self.capacity
        storage[writeIndex] = sample
        if count == Self.capacity {
            head = (head + 1) % Self.capacity
        } else {
            count += 1
        }
    }

    func clear() {
        head = 0
        count = 0
    }

    /// Drains all buffered samples in at most two contiguous zero-copy slices.
    func drain(into consumer: (UnsafePointer<StrokeSampleC>, Int) -> Void) {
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
final class EngineBridge {
    private static let mixingTrayDim = 512
    private static let mixingTrayByteCount = 512 * 512 * 4

    private var handleBox: EngineHandleBox?
    private let sampleRing = StrokeSampleRingBuffer()
    private var mixingTrayScratch = Data(count: EngineBridge.mixingTrayByteCount)
    private let displayP3Space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    var isAttached: Bool {
        handleBox?.raw != nil
    }

    @discardableResult
    func attach(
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
        handleBox = EngineHandleBox(raw: raw)
        engineLogger.info("Attached Rust watercolor engine (\(surfaceWidth, privacy: .public)x\(surfaceHeight, privacy: .public) @ \(scaleFactor, privacy: .public)x)")
        return true
    }

    func shutdown() {
        sampleRing.clear()
        handleBox?.destroyNow()
        handleBox = nil
    }

    // MARK: - Surface & Viewport

    func resizeSurface(width: UInt32, height: UInt32, scaleFactor: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_resize_surface(handle, max(width, 1), max(height, 1), max(scaleFactor, 1.0))
    }

    func setCanvasPreset(_ preset: CanvasPresetChoice) {
        guard let handle = handleBox?.raw else { return }
        sampleRing.clear()
        engine_set_canvas_preset(handle, preset.ffiValue)
    }

    func setViewport(_ camera: ViewportCamera) {
        guard let handle = handleBox?.raw else { return }
        engine_set_viewport(handle, camera.ffiState)
    }

    func setStudioTheme(_ theme: StudioThemeChoice) {
        guard let handle = handleBox?.raw else { return }
        engine_set_studio_theme(handle, theme.ffiValue)
    }

    func setRenderMode(moistureMap: Bool) {
        guard let handle = handleBox?.raw else { return }
        let mode = moistureMap
            ? UInt32(AvppRenderMode_MoistureMap.rawValue)
            : UInt32(AvppRenderMode_StudioPaper.rawValue)
        engine_set_render_mode(handle, mode)
    }

    // MARK: - Tools, Pigments & Recipes

    func setTool(_ tool: ToolChoice) {
        guard let handle = handleBox?.raw else { return }
        engine_set_tool(handle, tool.ffiValue)
    }

    func setPigmentIndex(_ index: UInt32) {
        guard let handle = handleBox?.raw else { return }
        engine_set_pigment(handle, index)
    }

    func setPigmentRecipe(_ recipe: PigmentRecipeModel) {
        guard let handle = handleBox?.raw else { return }
        engine_set_pigment_recipe(handle, recipe.ffiValue)
    }

    func activePigmentRecipe() -> PigmentRecipeModel {
        guard let handle = handleBox?.raw else { return .single(slot: 0, water: 0.65, load: 0.72) }
        return PigmentRecipeModel(cValue: engine_get_pigment_recipe(handle))
    }

    @discardableResult
    func setCustomPigment(
        slot: UInt32,
        r: Float,
        g: Float,
        b: Float,
        opacity: CustomOpacityChoice,
        name: String
    ) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        return name.withCString { cStr in
            engine_set_custom_pigment(handle, slot, r, g, b, opacity.ffiValue, cStr)
        }
    }

    func rinseBrush() {
        guard let handle = handleBox?.raw else { return }
        engine_rinse_brush(handle)
    }

    func setBrushSize(_ sizePx: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_brush_size(handle, sizePx)
    }

    func setBrushWater(_ water: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_brush_water(handle, water)
    }

    func setBrushLoad(_ load: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_brush_load(handle, load)
    }

    // MARK: - Input Curves, Support & Physics

    func setStabilization(_ mode: StabilizationChoice) {
        guard let handle = handleBox?.raw else { return }
        engine_set_stabilization(handle, mode.ffiValue)
    }

    func setPressurePreset(_ preset: PressurePresetChoice) {
        guard let handle = handleBox?.raw else { return }
        engine_set_pressure_preset(handle, preset.ffiValue)
    }

    func setPressureSpline(_ spline: PressureSplineState) {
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

    func setSupport(kind: SupportKindChoice, warmth: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_support(handle, kind.ffiValue, warmth)
    }

    func supportKind() -> SupportKindChoice {
        guard let handle = handleBox?.raw else { return .coldPress }
        return SupportKindChoice(ffiRawValue: engine_get_support_kind(handle))
    }

    func supportWarmth() -> Float {
        guard let handle = handleBox?.raw else { return 0.35 }
        return engine_get_support_warmth(handle)
    }

    func setGravity(x: Float, y: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_gravity(handle, x, y)
    }

    func setDryingPaused(_ paused: Bool) {
        guard let handle = handleBox?.raw else { return }
        engine_set_drying_paused(handle, paused)
    }

    func setDryingSpeed(_ speed: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_drying_speed(handle, speed)
    }

    // MARK: - Stroke Samples & Canvas Actions

    func enqueueStrokeSample(_ sample: StrokeSampleC) {
        if sampleRing.isFull {
            drainStrokeSamples()
        }
        sampleRing.append(sample)
    }

    func drainStrokeSamples() {
        guard let handle = handleBox?.raw else {
            sampleRing.clear()
            return
        }
        sampleRing.drain { ptr, count in
            engine_push_stroke_samples(handle, ptr, UInt(count))
        }
    }

    func wetEntireSupport(amount: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_wet_entire_support(handle, amount)
    }

    func dryInstantly() {
        guard let handle = handleBox?.raw else { return }
        engine_dry_instantly(handle)
    }

    func clearCanvas() {
        guard let handle = handleBox?.raw else { return }
        sampleRing.clear()
        engine_clear_canvas(handle)
    }

    // MARK: - Layers

    func layerCount() -> UInt32 {
        guard let handle = handleBox?.raw else { return 0 }
        return engine_layer_count(handle)
    }

    func activeLayerIndex() -> UInt32 {
        guard let handle = handleBox?.raw else { return 0 }
        return engine_active_layer_index(handle)
    }

    func layerInfo(at index: UInt32) -> LayerItem? {
        guard let handle = handleBox?.raw else { return nil }
        let c = engine_get_layer_info(handle, index)
        return LayerItem(index: Int(index), cValue: c)
    }

    @discardableResult
    func addLayer(name: String) -> UInt32 {
        guard let handle = handleBox?.raw else { return UInt32.max }
        return name.withCString { cStr in
            engine_add_layer(handle, cStr)
        }
    }

    @discardableResult
    func duplicateLayer(at index: UInt32) -> Int32 {
        guard let handle = handleBox?.raw else { return -1 }
        return engine_duplicate_layer(handle, index)
    }

    @discardableResult
    func deleteLayer(at index: UInt32) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        return engine_delete_layer(handle, index)
    }

    @discardableResult
    func selectLayer(at index: UInt32) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        return engine_select_layer(handle, index)
    }

    @discardableResult
    func moveLayer(from: UInt32, to: UInt32) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        return engine_move_layer(handle, from, to)
    }

    func setLayerVisibility(at index: UInt32, visible: Bool) {
        guard let handle = handleBox?.raw else { return }
        engine_set_layer_visibility(handle, index, visible)
    }

    func setLayerOpacity(at index: UInt32, opacity: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_layer_opacity(handle, index, opacity)
    }

    func setLayerLocked(at index: UInt32, locked: Bool) {
        guard let handle = handleBox?.raw else { return }
        engine_set_layer_locked(handle, index, locked)
    }

    func renameLayer(at index: UInt32, name: String) {
        guard let handle = handleBox?.raw else { return }
        name.withCString { cStr in
            engine_rename_layer(handle, index, cStr)
        }
    }

    @discardableResult
    func mergeLayerDown(at index: UInt32) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        return engine_merge_layer_down(handle, index)
    }

    // MARK: - Mixing Tray & Physical Sampling

    func strokeMixingTray(
        x: Float,
        y: Float,
        prevX: Float,
        prevY: Float,
        pressure: Float,
        isStart: Bool
    ) {
        guard let handle = handleBox?.raw else { return }
        engine_stroke_mixing_tray(handle, x, y, prevX, prevY, pressure, isStart)
    }

    func sampleMixingTray(x: Float, y: Float) -> PigmentRecipeModel {
        guard let handle = handleBox?.raw else { return .cleanWater() }
        return PigmentRecipeModel(cValue: engine_sample_mixing_tray(handle, x, y))
    }

    func clearMixingTray() {
        guard let handle = handleBox?.raw else { return }
        engine_clear_mixing_tray(handle)
    }

    func renderMixingTrayImage() -> CGImage? {
        guard let handle = handleBox?.raw else { return nil }
        if mixingTrayScratch.count != Self.mixingTrayByteCount {
            mixingTrayScratch = Data(count: Self.mixingTrayByteCount)
        }
        let ok = mixingTrayScratch.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            return engine_render_mixing_tray_rgba8(handle, base, UInt(raw.count))
        }
        guard ok else { return nil }

        let copy = Data(mixingTrayScratch)
        guard let provider = CGDataProvider(data: copy as CFData) else { return nil }
        return CGImage(
            width: Self.mixingTrayDim,
            height: Self.mixingTrayDim,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: Self.mixingTrayDim * 4,
            space: displayP3Space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    func sampleCanvasPhysical(x: Float, y: Float) -> SampledRecipeResultModel {
        guard let handle = handleBox?.raw else {
            return SampledRecipeResultModel(cValue: AvppSampledRecipeC())
        }
        return SampledRecipeResultModel(cValue: engine_sample_canvas_physical(handle, x, y))
    }

    // MARK: - Undo / Redo & Documents

    @discardableResult
    func undo() -> Bool {
        guard let handle = handleBox?.raw else { return false }
        return engine_undo(handle)
    }

    @discardableResult
    func redo() -> Bool {
        guard let handle = handleBox?.raw else { return false }
        return engine_redo(handle)
    }

    func newDocument(preset: CanvasPresetChoice, support: SupportKindChoice, warmth: Float) {
        guard let handle = handleBox?.raw else { return }
        sampleRing.clear()
        engine_new_document(handle, preset.ffiValue, support.ffiValue, warmth)
    }

    @discardableResult
    func saveAvpp(path: String) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        return path.withCString { cStr in
            engine_save_avpp(handle, cStr)
        }
    }

    @discardableResult
    func loadAvpp(path: String) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        sampleRing.clear()
        return path.withCString { cStr in
            engine_load_avpp(handle, cStr)
        }
    }

    @discardableResult
    func exportImage(path: String, format: ExportFormatChoice) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        return path.withCString { cStr in
            engine_export_image(handle, cStr, format.ffiValue)
        }
    }

    // MARK: - Frame Loop & Telemetry

    @discardableResult
    func tickAndRender(dtSec: Float) -> Bool {
        guard let handle = handleBox?.raw else { return false }
        drainStrokeSamples()
        return engine_tick_and_render(handle, dtSec)
    }

    func pollTelemetry() -> TelemetrySnapshot {
        guard let handle = handleBox?.raw else { return TelemetrySnapshot() }
        return TelemetrySnapshot(cValue: engine_get_telemetry(handle))
    }
}
