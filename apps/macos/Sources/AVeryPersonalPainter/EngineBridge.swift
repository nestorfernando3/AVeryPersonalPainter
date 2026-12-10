import CAvppEngine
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
    private var handleBox: EngineHandleBox?
    private let sampleRing = StrokeSampleRingBuffer()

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

    func setTool(_ tool: ToolChoice) {
        guard let handle = handleBox?.raw else { return }
        engine_set_tool(handle, tool.ffiValue)
    }

    func setPigment(_ pigment: PigmentChoice) {
        guard let handle = handleBox?.raw else { return }
        engine_set_pigment(handle, pigment.ffiValue)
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

    func setStabilization(_ mode: StabilizationChoice) {
        guard let handle = handleBox?.raw else { return }
        engine_set_stabilization(handle, mode.ffiValue)
    }

    func setPressurePreset(_ preset: PressurePresetChoice) {
        guard let handle = handleBox?.raw else { return }
        engine_set_pressure_preset(handle, preset.ffiValue)
    }

    func setGravity(x: Float, y: Float) {
        guard let handle = handleBox?.raw else { return }
        engine_set_gravity(handle, x, y)
    }

    func setDryingPaused(_ paused: Bool) {
        guard let handle = handleBox?.raw else { return }
        engine_set_drying_paused(handle, paused)
    }

    func setRenderMode(moistureMap: Bool) {
        guard let handle = handleBox?.raw else { return }
        let mode = moistureMap
            ? UInt32(AvppRenderMode_MoistureMap.rawValue)
            : UInt32(AvppRenderMode_StudioPaper.rawValue)
        engine_set_render_mode(handle, mode)
    }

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
