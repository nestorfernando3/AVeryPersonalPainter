import CAvppEngine
import CoreGraphics
import Foundation
import Observation
import SwiftUI

enum PigmentChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case ultramarineBlue = 0
    case indianYellow = 1
    case burntUmber = 2

    var id: UInt32 { rawValue }

    var name: String {
        switch self {
        case .ultramarineBlue: "Azul Ultramar"
        case .indianYellow: "Amarillo Indio"
        case .burntUmber: "Tierra Sombra Tostada"
        }
    }

    var shortName: String {
        switch self {
        case .ultramarineBlue: "Ultramar"
        case .indianYellow: "Am. Indio"
        case .burntUmber: "Sombra"
        }
    }

    var code: String {
        switch self {
        case .ultramarineBlue: "PB29"
        case .indianYellow: "PY110"
        case .burntUmber: "PBr7"
        }
    }

    var traitCaption: String {
        switch self {
        case .ultramarineBlue: "Granulación alta · transparente"
        case .indianYellow: "Luminoso · muy transparente"
        case .burntUmber: "Semiopaco · tierra cálida"
        }
    }

    var swatchColor: Color {
        switch self {
        case .ultramarineBlue:
            Color(.displayP3, red: 0.12, green: 0.23, blue: 0.66, opacity: 1.0)
        case .indianYellow:
            Color(.displayP3, red: 0.92, green: 0.65, blue: 0.08, opacity: 1.0)
        case .burntUmber:
            Color(.displayP3, red: 0.36, green: 0.21, blue: 0.13, opacity: 1.0)
        }
    }

    var swatchHighlight: Color {
        switch self {
        case .ultramarineBlue:
            Color(.displayP3, red: 0.24, green: 0.39, blue: 0.84, opacity: 1.0)
        case .indianYellow:
            Color(.displayP3, red: 0.99, green: 0.82, blue: 0.20, opacity: 1.0)
        case .burntUmber:
            Color(.displayP3, red: 0.52, green: 0.32, blue: 0.20, opacity: 1.0)
        }
    }

    var swatchDeep: Color {
        switch self {
        case .ultramarineBlue:
            Color(.displayP3, red: 0.06, green: 0.11, blue: 0.40, opacity: 1.0)
        case .indianYellow:
            Color(.displayP3, red: 0.72, green: 0.43, blue: 0.02, opacity: 1.0)
        case .burntUmber:
            Color(.displayP3, red: 0.20, green: 0.11, blue: 0.06, opacity: 1.0)
        }
    }

    var ffiValue: UInt32 {
        switch self {
        case .ultramarineBlue: UInt32(AvppPigmentId_UltramarineBlue.rawValue)
        case .indianYellow: UInt32(AvppPigmentId_IndianYellow.rawValue)
        case .burntUmber: UInt32(AvppPigmentId_BurntUmber.rawValue)
        }
    }
}

enum ToolChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case watercolorRound = 0
    case waterBrush = 1

    var id: UInt32 { rawValue }

    var name: String {
        switch self {
        case .watercolorRound: "Pincel Redondo"
        case .waterBrush: "Pincel de Agua"
        }
    }

    var symbolName: String {
        switch self {
        case .watercolorRound: "paintbrush.pointed.fill"
        case .waterBrush: "drop.fill"
        }
    }

    var ffiValue: UInt32 {
        switch self {
        case .watercolorRound: UInt32(AvppToolKind_WatercolorRound.rawValue)
        case .waterBrush: UInt32(AvppToolKind_WaterBrush.rawValue)
        }
    }
}

enum CanvasPresetChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case preset2K = 0
    case preset4K = 1

    var id: UInt32 { rawValue }

    var label: String {
        switch self {
        case .preset2K: "2K"
        case .preset4K: "4K"
        }
    }

    var detailLabel: String {
        switch self {
        case .preset2K: "2048²"
        case .preset4K: "4096²"
        }
    }

    var pixelSize: CGSize {
        switch self {
        case .preset2K: CGSize(width: 2048, height: 2048)
        case .preset4K: CGSize(width: 4096, height: 4096)
        }
    }

    var ffiValue: UInt32 {
        switch self {
        case .preset2K: UInt32(AvppCanvasPreset_Canvas2K.rawValue)
        case .preset4K: UInt32(AvppCanvasPreset_Canvas4K.rawValue)
        }
    }
}

enum StabilizationChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case directOneEuro = 0
    case smoothCircular = 1

    var id: UInt32 { rawValue }

    var label: String {
        switch self {
        case .directOneEuro: "1€ Directo"
        case .smoothCircular: "Suave"
        }
    }

    var ffiValue: UInt32 {
        switch self {
        case .directOneEuro: UInt32(AvppStabilizationMode_DirectOneEuro.rawValue)
        case .smoothCircular: UInt32(AvppStabilizationMode_SmoothCircular.rawValue)
        }
    }
}

enum PressurePresetChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case soft = 0
    case balanced = 1
    case firm = 2

    var id: UInt32 { rawValue }

    var label: String {
        switch self {
        case .soft: "Suave"
        case .balanced: "Equilibrada"
        case .firm: "Firme"
        }
    }

    var ffiValue: UInt32 {
        switch self {
        case .soft: UInt32(AvppPressurePreset_Soft.rawValue)
        case .balanced: UInt32(AvppPressurePreset_Balanced.rawValue)
        case .firm: UInt32(AvppPressurePreset_Firm.rawValue)
        }
    }
}

enum StrokePhaseChoice: Sendable {
    case down
    case move
    case up
    case hover
    case cancel

    var ffiValue: UInt8 {
        switch self {
        case .down: UInt8(AvppStrokePhase_Down.rawValue)
        case .move: UInt8(AvppStrokePhase_Move.rawValue)
        case .up: UInt8(AvppStrokePhase_Up.rawValue)
        case .hover: UInt8(AvppStrokePhase_Hover.rawValue)
        case .cancel: UInt8(AvppStrokePhase_Cancel.rawValue)
        }
    }
}

enum PointerKindChoice: Sendable {
    case pen
    case eraser
    case mouse
    case trackpad

    var isStylus: Bool {
        self == .pen || self == .eraser
    }

    var ffiValue: UInt8 {
        switch self {
        case .pen: UInt8(AvppPointerKind_Pen.rawValue)
        case .eraser: UInt8(AvppPointerKind_Eraser.rawValue)
        case .mouse: UInt8(AvppPointerKind_Mouse.rawValue)
        case .trackpad: UInt8(AvppPointerKind_Trackpad.rawValue)
        }
    }
}

enum WetStatus: UInt32, Sendable {
    case dry = 0
    case wetActive = 1
    case wetPaused = 2

    init(rawEngineValue: UInt32) {
        switch rawEngineValue {
        case 1: self = .wetActive
        case 2: self = .wetPaused
        default: self = .dry
        }
    }

    var label: String {
        switch self {
        case .dry: "Seco"
        case .wetActive: "Húmedo"
        case .wetPaused: "Húmedo (pausa)"
        }
    }
}

struct ViewportCamera: Equatable, Sendable {
    static let fitMarginFactor: Double = 0.90
    static let minZoom: Float = 0.15
    static let maxZoom: Float = 12.0
    static let rotationSnapThresholdRad: Float = 3.5 * .pi / 180.0

    var panX: Float = 0.0
    var panY: Float = 0.0
    var zoom: Float = 1.0
    var rotationRad: Float = 0.0
    var flipX: Bool = false

    var isDefault: Bool {
        abs(panX) < 0.5 && abs(panY) < 0.5 && abs(zoom - 1.0) < 0.005 && abs(rotationRad) < 0.001 && !flipX
    }

    var rotationDegrees: Double {
        let deg = Double(rotationRad) * 180.0 / .pi
        var normalized = deg.truncatingRemainder(dividingBy: 360.0)
        if normalized > 180.0 { normalized -= 360.0 }
        if normalized < -180.0 { normalized += 360.0 }
        return normalized
    }

    var ffiState: ViewportStateC {
        ViewportStateC(
            pan_x: panX,
            pan_y: panY,
            zoom: zoom,
            rotation_rad: rotationRad,
            flip_x: flipX ? 1 : 0,
            _pad: (0, 0, 0)
        )
    }

    mutating func reset() {
        panX = 0.0
        panY = 0.0
        zoom = 1.0
        rotationRad = 0.0
        flipX = false
    }

    func fitScale(viewSize: CGSize, canvasSize: CGSize) -> Double {
        guard viewSize.width > 0, viewSize.height > 0,
              canvasSize.width > 0, canvasSize.height > 0 else {
            return 1.0
        }
        return Self.fitMarginFactor * min(
            Double(viewSize.width) / Double(canvasSize.width),
            Double(viewSize.height) / Double(canvasSize.height)
        )
    }

    func effectiveScreenScale(viewSize: CGSize, canvasSize: CGSize) -> Double {
        max(fitScale(viewSize: viewSize, canvasSize: canvasSize) * Double(zoom), 1e-6)
    }

    /// Exact scale-invariant inverse transform matching `engine-gpu` viewport shader:
    /// 1. `dx = (sx - viewW/2) / (fitScale * zoom)`, `dy = (sy - viewH/2) / (fitScale * zoom)`
    /// 2. If `flip_x`, `dx = -dx`
    /// 3. Rotate by `-rotation_rad`
    /// 4. `canvasX = canvasW/2 + rx - pan_x`, `canvasY = canvasH/2 + ry - pan_y`
    func screenToCanvas(
        screenPointYDown: CGPoint,
        viewSize: CGSize,
        canvasSize: CGSize
    ) -> CGPoint {
        let scale = effectiveScreenScale(viewSize: viewSize, canvasSize: canvasSize)
        var dx = (Double(screenPointYDown.x) - Double(viewSize.width) * 0.5) / scale
        let dy = (Double(screenPointYDown.y) - Double(viewSize.height) * 0.5) / scale
        if flipX {
            dx = -dx
        }
        let c = cos(Double(rotationRad))
        let s = sin(Double(rotationRad))
        let rx = dx * c + dy * s
        let ry = -dx * s + dy * c
        let cx = Double(canvasSize.width) * 0.5 + rx - Double(panX)
        let cy = Double(canvasSize.height) * 0.5 + ry - Double(panY)
        return CGPoint(x: cx, y: cy)
    }

    mutating func anchorCanvasPoint(
        _ canvasPoint: CGPoint,
        at screenPointYDown: CGPoint,
        viewSize: CGSize,
        canvasSize: CGSize
    ) {
        let scale = effectiveScreenScale(viewSize: viewSize, canvasSize: canvasSize)
        var dx = (Double(screenPointYDown.x) - Double(viewSize.width) * 0.5) / scale
        let dy = (Double(screenPointYDown.y) - Double(viewSize.height) * 0.5) / scale
        if flipX {
            dx = -dx
        }
        let c = cos(Double(rotationRad))
        let s = sin(Double(rotationRad))
        let rx = dx * c + dy * s
        let ry = -dx * s + dy * c
        panX = Float(Double(canvasSize.width) * 0.5 + rx - Double(canvasPoint.x))
        panY = Float(Double(canvasSize.height) * 0.5 + ry - Double(canvasPoint.y))
    }

    mutating func panByScreenDelta(
        dx screenDX: Double,
        dy screenDY: Double,
        viewSize: CGSize,
        canvasSize: CGSize
    ) {
        let scale = effectiveScreenScale(viewSize: viewSize, canvasSize: canvasSize)
        var dx = screenDX / scale
        let dy = screenDY / scale
        if flipX {
            dx = -dx
        }
        let c = cos(Double(rotationRad))
        let s = sin(Double(rotationRad))
        let rx = dx * c + dy * s
        let ry = -dx * s + dy * c
        panX += Float(rx)
        panY += Float(ry)
    }

    func azimuthToCanvasSpace(_ screenAzimuthRad: Float) -> Float {
        var ux = cos(Double(screenAzimuthRad))
        let uy = sin(Double(screenAzimuthRad))
        if flipX {
            ux = -ux
        }
        let c = cos(Double(rotationRad))
        let s = sin(Double(rotationRad))
        let cx = ux * c + uy * s
        let cy = -ux * s + uy * c
        var angle = atan2(cy, cx)
        if angle < 0 {
            angle += 2.0 * .pi
        }
        return Float(angle)
    }

    static func normalizedAngle(_ radians: Float) -> Float {
        let twoPi = Float.pi * 2.0
        var r = radians.truncatingRemainder(dividingBy: twoPi)
        if r > .pi { r -= twoPi }
        if r < -.pi { r += twoPi }
        return r
    }
}

struct TelemetrySnapshot: Equatable, Sendable {
    var fps: Float = 0.0
    var gpuFrameMs: Float = 0.0
    var simHz: Float = 60.0
    var activeTiles: UInt32 = 0
    var totalTiles: UInt32 = 1024
    var wetStatus: WetStatus = .dry
    var canvasWidth: UInt32 = 2048
    var canvasHeight: UInt32 = 2048
    var vramBytes: UInt64 = 0
    var brushWaterRemaining: Float = 1.0
    var brushPigmentRemaining: Float = 1.0

    var vramMiB: Double {
        Double(vramBytes) / (1024.0 * 1024.0)
    }

    init() {}

    init(cValue: EngineTelemetryC) {
        self.fps = cValue.fps.isFinite ? cValue.fps : 0.0
        self.gpuFrameMs = cValue.gpu_frame_ms.isFinite ? cValue.gpu_frame_ms : 0.0
        self.simHz = cValue.sim_hz.isFinite ? cValue.sim_hz : 0.0
        self.activeTiles = cValue.active_tiles
        self.totalTiles = cValue.total_tiles
        self.wetStatus = WetStatus(rawEngineValue: cValue.wet_state)
        self.canvasWidth = cValue.canvas_width
        self.canvasHeight = cValue.canvas_height
        self.vramBytes = cValue.vram_bytes
        self.brushWaterRemaining = cValue.brush_water_remaining.isFinite
            ? min(max(cValue.brush_water_remaining, 0.0), 1.0)
            : 0.0
        self.brushPigmentRemaining = cValue.brush_pigment_remaining.isFinite
            ? min(max(cValue.brush_pigment_remaining, 0.0), 1.0)
            : 0.0
    }
}

@MainActor
@Observable
final class StudioModel {
    static let minBrushSize: Float = 4.0
    static let maxBrushSize: Float = 320.0

    let engineBridge = EngineBridge()

    var selectedPigment: PigmentChoice = .ultramarineBlue {
        didSet { engineBridge.setPigment(selectedPigment) }
    }

    var selectedTool: ToolChoice = .watercolorRound {
        didSet { engineBridge.setTool(selectedTool) }
    }

    var stylusEraserActive: Bool = false

    var brushSize: Float = 48.0 {
        didSet {
            let clamped = min(max(brushSize, Self.minBrushSize), Self.maxBrushSize)
            if clamped != brushSize {
                brushSize = clamped
                return
            }
            engineBridge.setBrushSize(clamped)
            onBrushVisualChanged?()
        }
    }

    var brushWater: Float = 0.65 {
        didSet {
            let clamped = min(max(brushWater, 0.0), 1.0)
            if clamped != brushWater {
                brushWater = clamped
                return
            }
            engineBridge.setBrushWater(clamped)
        }
    }

    var brushLoad: Float = 0.72 {
        didSet {
            let clamped = min(max(brushLoad, 0.0), 1.0)
            if clamped != brushLoad {
                brushLoad = clamped
                return
            }
            engineBridge.setBrushLoad(clamped)
        }
    }

    var canvasPreset: CanvasPresetChoice = .preset2K {
        didSet {
            guard oldValue != canvasPreset else { return }
            engineBridge.setCanvasPreset(canvasPreset)
            resetCamera()
            onBrushVisualChanged?()
        }
    }

    var renderMoistureMap: Bool = false {
        didSet { engineBridge.setRenderMode(moistureMap: renderMoistureMap) }
    }

    var dryingPaused: Bool = false {
        didSet { engineBridge.setDryingPaused(dryingPaused) }
    }

    var stabilization: StabilizationChoice = .directOneEuro {
        didSet { engineBridge.setStabilization(stabilization) }
    }

    var pressurePreset: PressurePresetChoice = .balanced {
        didSet { engineBridge.setPressurePreset(pressurePreset) }
    }

    var gravityX: Float = 0.0
    var gravityY: Float = 0.0

    var isGravityExpanded: Bool = false
    var isFocusMode: Bool = false
    var isActivelyPainting: Bool = false
    var showTelemetryHUD: Bool = true

    var camera: ViewportCamera = ViewportCamera()
    var telemetry: TelemetrySnapshot = TelemetrySnapshot()

    @ObservationIgnored
    var onBrushVisualChanged: (() -> Void)?

    var activeCanvasSize: CGSize {
        if telemetry.canvasWidth > 0 && telemetry.canvasHeight > 0 {
            return CGSize(width: CGFloat(telemetry.canvasWidth), height: CGFloat(telemetry.canvasHeight))
        }
        return canvasPreset.pixelSize
    }

    var gravityAngleDegrees: Double {
        let mag = min(hypot(Double(gravityX), Double(gravityY)), 1.0)
        return mag * 45.0
    }

    func setGravity(x: Float, y: Float) {
        let mag = hypot(x, y)
        let clampedX: Float
        let clampedY: Float
        if mag > 1.0 {
            clampedX = x / mag
            clampedY = y / mag
        } else {
            clampedX = x
            clampedY = y
        }
        gravityX = clampedX
        gravityY = clampedY
        engineBridge.setGravity(x: clampedX, y: clampedY)
    }

    func resetGravity() {
        setGravity(x: 0.0, y: 0.0)
    }

    func updateCamera(_ newCamera: ViewportCamera) {
        camera = newCamera
        engineBridge.setViewport(newCamera)
        onBrushVisualChanged?()
    }

    func resetCamera() {
        var next = camera
        next.reset()
        updateCamera(next)
    }

    func toggleFlipX() {
        var next = camera
        next.flipX.toggle()
        updateCamera(next)
    }

    func toggleRoundAndWaterBrush() {
        selectedTool = (selectedTool == .watercolorRound) ? .waterBrush : .watercolorRound
    }

    func toggleFocusMode() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isFocusMode.toggle()
        }
    }

    func adjustBrushSize(byMultiplier multiplier: Float) {
        let next = (brushSize * multiplier).rounded()
        let nudged: Float
        if next == brushSize {
            nudged = multiplier > 1.0 ? brushSize + 1.0 : brushSize - 1.0
        } else {
            nudged = next
        }
        brushSize = min(max(nudged, Self.minBrushSize), Self.maxBrushSize)
    }

    func wetEntireSupport(amount: Float = 0.65) {
        engineBridge.wetEntireSupport(amount: amount)
    }

    func dryInstantly() {
        engineBridge.dryInstantly()
    }

    func clearCanvas() {
        engineBridge.clearCanvas()
    }

    func syncEngineConfiguration() {
        engineBridge.setTool(selectedTool)
        engineBridge.setPigment(selectedPigment)
        engineBridge.setBrushSize(brushSize)
        engineBridge.setBrushWater(brushWater)
        engineBridge.setBrushLoad(brushLoad)
        engineBridge.setStabilization(stabilization)
        engineBridge.setPressurePreset(pressurePreset)
        engineBridge.setGravity(x: gravityX, y: gravityY)
        engineBridge.setDryingPaused(dryingPaused)
        engineBridge.setRenderMode(moistureMap: renderMoistureMap)
        engineBridge.setViewport(camera)
    }
}
