import CAvppEngine
import CoreGraphics
import Darwin
import Foundation
import QuartzCore
import os

private let engineLogger = Logger(
    subsystem: "org.averypersonalpainter.AVeryPersonalPainter",
    category: "EngineBridge"
)

// MARK: - Structured FFI Status & Typed Engine Errors

/// Typed Swift projection of the Rust C ABI `AvppStatus` enum (`engine_last_status()`).
public enum EngineStatusCode: Equatable, Hashable, Sendable {
    case ok
    case nullHandle
    case invalidHandle
    case invalidArgument
    case ioError
    case corruptDocument
    case gpuError
    case poisoned
    case internalPanic
    case bufferTooSmall
    case unknown(UInt32)

    public static let knownCases: [EngineStatusCode] = [
        .ok,
        .nullHandle,
        .invalidHandle,
        .invalidArgument,
        .ioError,
        .corruptDocument,
        .gpuError,
        .poisoned,
        .internalPanic,
        .bufferTooSmall,
    ]

    public init(ffiRawValue: UInt32) {
        switch ffiRawValue {
        case UInt32(AvppStatus_Ok.rawValue):
            self = .ok
        case UInt32(AvppStatus_NullHandle.rawValue):
            self = .nullHandle
        case UInt32(AvppStatus_InvalidHandle.rawValue):
            self = .invalidHandle
        case UInt32(AvppStatus_InvalidArgument.rawValue):
            self = .invalidArgument
        case UInt32(AvppStatus_IoError.rawValue):
            self = .ioError
        case UInt32(AvppStatus_CorruptDocument.rawValue):
            self = .corruptDocument
        case UInt32(AvppStatus_GpuError.rawValue):
            self = .gpuError
        case UInt32(AvppStatus_Poisoned.rawValue):
            self = .poisoned
        case UInt32(AvppStatus_InternalPanic.rawValue):
            self = .internalPanic
        case UInt32(AvppStatus_BufferTooSmall.rawValue):
            self = .bufferTooSmall
        default:
            self = .unknown(ffiRawValue)
        }
    }

    public var rawValue: UInt32 {
        switch self {
        case .ok: UInt32(AvppStatus_Ok.rawValue)
        case .nullHandle: UInt32(AvppStatus_NullHandle.rawValue)
        case .invalidHandle: UInt32(AvppStatus_InvalidHandle.rawValue)
        case .invalidArgument: UInt32(AvppStatus_InvalidArgument.rawValue)
        case .ioError: UInt32(AvppStatus_IoError.rawValue)
        case .corruptDocument: UInt32(AvppStatus_CorruptDocument.rawValue)
        case .gpuError: UInt32(AvppStatus_GpuError.rawValue)
        case .poisoned: UInt32(AvppStatus_Poisoned.rawValue)
        case .internalPanic: UInt32(AvppStatus_InternalPanic.rawValue)
        case .bufferTooSmall: UInt32(AvppStatus_BufferTooSmall.rawValue)
        case .unknown(let raw): raw
        }
    }

    public var localizedLabel: String {
        switch self {
        case .ok:
            StudioL10n.string("Operación completada")
        case .nullHandle:
            StudioL10n.string("Motor gráfico no conectado")
        case .invalidHandle:
            StudioL10n.string("Identificador del motor gráfico inválido")
        case .invalidArgument:
            StudioL10n.string("Parámetro inválido")
        case .ioError:
            StudioL10n.string("Error de entrada/salida de archivo")
        case .corruptDocument:
            StudioL10n.string("Documento .avpp dañado o incompatible")
        case .gpuError:
            StudioL10n.string("Error del dispositivo gráfico (GPU)")
        case .poisoned:
            StudioL10n.string("Motor gráfico detenido por seguridad")
        case .internalPanic:
            StudioL10n.string("Error interno del motor de pintura")
        case .bufferTooSmall:
            StudioL10n.string("Búfer insuficiente")
        case .unknown(let raw):
            StudioL10n.string("Error desconocido del motor (\(Int(raw)))")
        }
    }
}

/// Typed, `Sendable`, `LocalizedError` capturing structured Rust FFI diagnostics across
/// `engine_last_status()`, `engine_last_error_message()`, `engine_is_poisoned()`,
/// `engine_is_device_lost()`, `engine_last_gpu_error()`, and `engine_abi_version()`.
public struct EngineError: LocalizedError, Equatable, Hashable, Sendable {
    public let status: EngineStatusCode
    public let diagnosticMessage: String
    public let gpuDiagnosticMessage: String?
    public let isPoisoned: Bool
    public let isDeviceLost: Bool
    public let isCancelled: Bool
    public let expectedABIVersion: UInt32?
    public let actualABIVersion: UInt32?

    public init(
        status: EngineStatusCode,
        diagnosticMessage: String,
        gpuDiagnosticMessage: String? = nil,
        isPoisoned: Bool = false,
        isDeviceLost: Bool = false,
        isCancelled: Bool = false,
        expectedABIVersion: UInt32? = nil,
        actualABIVersion: UInt32? = nil
    ) {
        self.status = status
        self.diagnosticMessage = diagnosticMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGPU = gpuDiagnosticMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.gpuDiagnosticMessage = (trimmedGPU?.isEmpty == false) ? trimmedGPU : nil
        self.isPoisoned = isPoisoned || status == .poisoned || status == .internalPanic
        self.isDeviceLost = isDeviceLost
        self.isCancelled = isCancelled
        self.expectedABIVersion = expectedABIVersion
        self.actualABIVersion = actualABIVersion
    }

    public static func abiMismatch(expected: UInt32, actual: UInt32) -> EngineError {
        EngineError(
            status: .invalidArgument,
            diagnosticMessage: StudioL10n.string(
                "Incompatibilidad de ABI entre la app y el motor nativo: se esperaba la versión \(Int(expected)), pero se encontró la versión \(Int(actual))."
            ),
            expectedABIVersion: expected,
            actualABIVersion: actual
        )
    }

    public static func engineNotAttached(operation: String) -> EngineError {
        EngineError(
            status: .nullHandle,
            diagnosticMessage: StudioL10n.string("El motor gráfico no está listo para completar «\(operation)».")
        )
    }

    public static func operationAlreadyInProgress() -> EngineError {
        EngineError(
            status: .invalidArgument,
            diagnosticMessage: StudioL10n.string("Ya hay una operación de archivo en curso. Espera a que termine antes de iniciar otra.")
        )
    }

    public static func operationCancelled() -> EngineError {
        EngineError(
            status: .ioError,
            diagnosticMessage: StudioL10n.string("Exportación cancelada por el usuario."),
            isCancelled: true
        )
    }

    public var isABIMismatch: Bool {
        expectedABIVersion != nil && actualABIVersion != nil && expectedABIVersion != actualABIVersion
    }

    /// True when the engine handle cannot safely continue and should be recreated cleanly.
    public var requiresEngineRecreation: Bool {
        !isABIMismatch && (isDeviceLost || isPoisoned || status == .poisoned || status == .internalPanic)
    }

    /// Best concrete diagnostic detail returned from Rust (preferring primary message + GPU detail).
    public var userFacingDiagnosticDetail: String {
        if !diagnosticMessage.isEmpty {
            if let gpu = gpuDiagnosticMessage, !diagnosticMessage.contains(gpu) {
                return "\(diagnosticMessage)\n(\(gpu))"
            }
            return diagnosticMessage
        }
        if let gpu = gpuDiagnosticMessage, !gpu.isEmpty {
            return gpu
        }
        return status.localizedLabel
    }

    public var errorDescription: String? {
        if isABIMismatch {
            return StudioL10n.string("Incompatibilidad de versión del motor gráfico")
        }
        if isDeviceLost {
            return StudioL10n.string("Se perdió la conexión con el dispositivo gráfico (GPU)")
        }
        if isPoisoned {
            return StudioL10n.string("El motor gráfico se detuvo tras un error interno")
        }
        return status.localizedLabel
    }

    public var failureReason: String? {
        userFacingDiagnosticDetail
    }

    public var recoverySuggestion: String? {
        if isABIMismatch {
            return StudioL10n.string("Recompila el motor Rust y la app macOS con la misma versión del repositorio.")
        }
        if requiresEngineRecreation {
            return StudioL10n.string("Recrea el motor gráfico para continuar pintando sin perder el documento ni la configuración del estudio.")
        }
        switch status {
        case .ioError:
            return StudioL10n.string("Comprueba los permisos de escritura o elige otra carpeta con «Guardar como…».")
        case .corruptDocument:
            return StudioL10n.string("El archivo parece dañado o incompleto; el lienzo actual se ha conservado intacto.")
        case .gpuError:
            return StudioL10n.string("Reintenta la operación o recrea el motor gráfico si el problema persiste.")
        default:
            return StudioL10n.string("Intenta de nuevo o guarda una copia en otra ubicación.")
        }
    }
}

/// Alias kept for clarity where callers refer to FFI failures as `EngineFailure`.
public typealias EngineFailure = EngineError

// MARK: - Off-Main-Thread Serial Engine File I/O Actor

/// Thread-safe cancellation flag shared between `@MainActor` Cancel controls (`Esc`/button),
/// Rust FFI `AvppProgressCallback`, and cooperative `TimelapseMovieWriter` encoding.
public final class ExportCancellationToken: Sendable {
    private let cancelledLock = OSAllocatedUnfairLock(initialState: false)

    public init() {}

    public var isCancelled: Bool {
        cancelledLock.withLock { $0 }
    }

    public func cancel() {
        cancelledLock.withLock { $0 = true }
    }
}

/// Structured progress snapshot emitted during long-running exports (GPU history replay + H.264 encode).
public struct ExportProgressUpdate: Equatable, Hashable, Sendable {
    public enum Phase: Equatable, Hashable, Sendable {
        case replayingFrames
        case encodingVideo
    }

    public let phase: Phase
    public let completed: Int
    public let total: Int

    public init(phase: Phase, completed: Int, total: Int) {
        self.phase = phase
        self.completed = max(0, completed)
        self.total = max(1, total)
    }

    /// Normalized completion fraction in `0.0...1.0` (0%–80% replay frames, 80%–100% H.264 encode).
    public var fractionCompleted: Double {
        let ratio = min(max(Double(completed) / Double(total), 0.0), 1.0)
        switch phase {
        case .replayingFrames:
            return ratio * 0.80
        case .encodingVideo:
            return 0.80 + ratio * 0.20
        }
    }
}

private final class TimelapseProgressCallbackContext: Sendable {
    let cancellationToken: ExportCancellationToken?
    let onProgress: (@Sendable (ExportProgressUpdate) -> Void)?

    init(
        cancellationToken: ExportCancellationToken?,
        onProgress: (@Sendable (ExportProgressUpdate) -> Void)?
    ) {
        self.cancellationToken = cancellationToken
        self.onProgress = onProgress
    }
}

private let timelapseProgressCTrampoline: @convention(c) (UnsafeMutableRawPointer?, UInt32, UInt32) -> Bool = {
    rawCtx, done, total in
    guard let rawCtx else { return true }
    let ctx = Unmanaged<TimelapseProgressCallbackContext>.fromOpaque(rawCtx).takeUnretainedValue()
    ctx.onProgress?(
        ExportProgressUpdate(
            phase: .replayingFrames,
            completed: Int(done),
            total: Int(total)
        )
    )
    return !(ctx.cancellationToken?.isCancelled ?? false)
}

/// Time-lapse export executed cooperatively on the background `EngineFileIOActor`: the engine
/// replays its undo history headlessly into PNG frames in a private temporary folder (streaming
/// progress and cancellation through `AvppProgressCallback`), then `TimelapseMovieWriter` encodes
/// them atomically to H.264 without touching the open document or any pre-existing target `.mov`.
enum TimelapseExportRunner {
    /// Longest side of the film (Full HD), kept small enough for fast encoding and sharing.
    static let maxSide: UInt32 = 1920

    struct Run: Sendable {
        let engineOK: Bool
        let encodeError: EngineError?
        let frameCount: Int
        let wasCancelled: Bool
    }

    static func runAsync(
        handleAddress: UInt,
        movieURL: URL,
        maxSide: UInt32 = maxSide,
        cancellationToken: ExportCancellationToken? = nil,
        onProgress: (@Sendable (ExportProgressUpdate) -> Void)? = nil
    ) async -> Run {
        if cancellationToken?.isCancelled == true || Task.isCancelled {
            return Run(engineOK: false, encodeError: nil, frameCount: 0, wasCancelled: true)
        }
        guard let handle = OpaquePointer(bitPattern: handleAddress) else {
            return Run(engineOK: false, encodeError: nil, frameCount: 0, wasCancelled: false)
        }

        let frames = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-timelapse-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: frames) }

        var report = AvppTimelapseResultC()
        let callbackContext = TimelapseProgressCallbackContext(
            cancellationToken: cancellationToken,
            onProgress: onProgress
        )
        let ok = withExtendedLifetime(callbackContext) {
            let userCtx = Unmanaged.passUnretained(callbackContext).toOpaque()
            return frames.path.withCString { cDir in
                engine_export_timelapse_frames(
                    handle,
                    cDir,
                    maxSide,
                    timelapseProgressCTrampoline,
                    userCtx,
                    &report
                )
            }
        }
        guard ok else {
            let cancelled = (cancellationToken?.isCancelled == true) || Task.isCancelled
            return Run(engineOK: false, encodeError: nil, frameCount: 0, wasCancelled: cancelled)
        }

        if cancellationToken?.isCancelled == true || Task.isCancelled {
            return Run(engineOK: true, encodeError: nil, frameCount: Int(report.frame_count), wasCancelled: true)
        }

        do {
            try await TimelapseMovieWriter.encode(
                frameDirectory: frames,
                frameCount: Int(report.frame_count),
                width: Int(report.width),
                height: Int(report.height),
                to: movieURL,
                isCancelled: { cancellationToken?.isCancelled ?? false },
                onProgress: { encoded, total in
                    onProgress?(
                        ExportProgressUpdate(
                            phase: .encodingVideo,
                            completed: encoded,
                            total: total
                        )
                    )
                }
            )
            return Run(engineOK: true, encodeError: nil, frameCount: Int(report.frame_count), wasCancelled: false)
        } catch is CancellationError {
            return Run(engineOK: true, encodeError: nil, frameCount: Int(report.frame_count), wasCancelled: true)
        } catch {
            return Run(
                engineOK: true,
                encodeError: EngineError(
                    status: .ioError,
                    diagnosticMessage: error.localizedDescription
                ),
                frameCount: Int(report.frame_count),
                wasCancelled: false
            )
        }
    }
}

private struct EngineFileIOOutcome: Sendable {
    let result: Result<Void, EngineError>
    let isPoisoned: Bool
    let isDeviceLost: Bool
    let gpuDiagnostic: String?
}

private enum HeadlessCanvasSpec: Sendable {
    case preset(UInt32)
    case custom(width: UInt32, height: UInt32)
}

private struct EngineHeadlessCreateOutcome: Sendable {
    let result: Result<UInt, EngineError>
}

/// Dedicated serial non-MainActor executor that runs blocking Rust `.avpp` save/load, autosave
/// atomic promotion + `fsync`, and PNG/JPEG export I/O off the main thread while `EngineBridge`
/// temporarily holds an exclusive handle lease so zero main-actor FFI calls race with Rust.
private actor EngineFileIOActor {
    func createHeadless(spec: HeadlessCanvasSpec) -> EngineHeadlessCreateOutcome {
        let raw: OpaquePointer?
        let fallbackDesc: String
        switch spec {
        case .preset(let presetFFI):
            raw = engine_create_headless(presetFFI)
            fallbackDesc = "engine_create_headless returned null for preset \(presetFFI)"
        case .custom(let width, let height):
            raw = engine_create_headless_custom(width, height)
            fallbackDesc = "engine_create_headless_custom returned null for \(width)x\(height)"
        }
        guard let raw else {
            let status = EngineStatusCode(ffiRawValue: engine_last_status())
            let message = EngineBridge.readLastErrorMessage()
            let resolvedStatus: EngineStatusCode = (status != .ok) ? status : .gpuError
            let error = EngineError(
                status: resolvedStatus,
                diagnosticMessage: message.isEmpty ? fallbackDesc : message
            )
            return EngineHeadlessCreateOutcome(result: .failure(error))
        }
        return EngineHeadlessCreateOutcome(result: .success(UInt(bitPattern: raw)))
    }

    func saveAvpp(handleAddress: UInt, path: String) -> EngineFileIOOutcome {
        guard let handle = OpaquePointer(bitPattern: handleAddress) else {
            return EngineFileIOOutcome(
                result: .failure(.engineNotAttached(operation: StudioL10n.string("Guardar obra"))),
                isPoisoned: false,
                isDeviceLost: false,
                gpuDiagnostic: nil
            )
        }
        let ok = path.withCString { cStr in
            engine_save_avpp(handle, cStr)
        }
        return Self.captureOutcome(ok: ok, handle: handle, fallbackContext: "engine_save_avpp")
    }

    func dryInstantly(handleAddress: UInt) -> EngineFileIOOutcome {
        guard let handle = OpaquePointer(bitPattern: handleAddress) else {
            return EngineFileIOOutcome(
                result: .failure(.engineNotAttached(operation: StudioL10n.string("Secado instantáneo"))),
                isPoisoned: false,
                isDeviceLost: false,
                gpuDiagnostic: nil
            )
        }
        engine_dry_instantly(handle)
        let healthy = !engine_is_poisoned(handle) && !engine_is_device_lost(handle)
        return Self.captureOutcome(ok: healthy, handle: handle, fallbackContext: "engine_dry_instantly")
    }

    func mergeLayerDown(handleAddress: UInt, index: UInt32) -> EngineFileIOOutcome {
        guard let handle = OpaquePointer(bitPattern: handleAddress) else {
            return EngineFileIOOutcome(
                result: .failure(.engineNotAttached(operation: StudioL10n.string("Fusionar hacia abajo"))),
                isPoisoned: false,
                isDeviceLost: false,
                gpuDiagnostic: nil
            )
        }
        let ok = engine_merge_layer_down(handle, index)
        return Self.captureOutcome(ok: ok, handle: handle, fallbackContext: "engine_merge_layer_down")
    }

    /// Returns the outcome and whether any paint changed. `replacingLast` first undoes the previous edit.
    func editRegion(
        handleAddress: UInt,
        outline: [Float],
        transform: [Float],
        mode: RegionEditMode,
        replacingLast: Bool
    ) -> (EngineFileIOOutcome, Bool) {
        guard let handle = OpaquePointer(bitPattern: handleAddress) else {
            return (Self.detachedOutcome(StudioL10n.string("Selección")), false)
        }
        if replacingLast { _ = engine_undo(handle) }
        let code = engine_edit_region(handle, outline, UInt(outline.count / 2), transform, mode.rawValue)
        return (
            Self.captureOutcome(ok: code >= 0, handle: handle, fallbackContext: "engine_edit_region"),
            code > 0
        )
    }

    func importImageLayer(handleAddress: UInt, image: ImportedImage, name: String) -> EngineFileIOOutcome {
        guard let handle = OpaquePointer(bitPattern: handleAddress) else {
            return Self.detachedOutcome(StudioL10n.string("Importar imagen"))
        }
        let index = image.rgba.withUnsafeBytes { raw in
            engine_import_image_layer(
                handle, name, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(image.width), UInt32(image.height)
            )
        }
        return Self.captureOutcome(
            ok: index != UInt32.max, handle: handle, fallbackContext: "engine_import_image_layer"
        )
    }

    func cropCanvas(handleAddress: UInt, x: Int32, y: Int32, width: UInt32, height: UInt32) -> EngineFileIOOutcome {
        guard let handle = OpaquePointer(bitPattern: handleAddress) else {
            return Self.detachedOutcome(StudioL10n.string("Recortar el pliego"))
        }
        let ok = engine_crop_canvas(handle, x, y, width, height)
        return Self.captureOutcome(ok: ok, handle: handle, fallbackContext: "engine_crop_canvas")
    }

    private static func detachedOutcome(_ operation: String) -> EngineFileIOOutcome {
        EngineFileIOOutcome(
            result: .failure(.engineNotAttached(operation: operation)),
            isPoisoned: false,
            isDeviceLost: false,
            gpuDiagnostic: nil
        )
    }

    func loadAvpp(handleAddress: UInt, path: String) -> EngineFileIOOutcome {
        guard let handle = OpaquePointer(bitPattern: handleAddress) else {
            return EngineFileIOOutcome(
                result: .failure(.engineNotAttached(operation: StudioL10n.string("Abrir obra"))),
                isPoisoned: false,
                isDeviceLost: false,
                gpuDiagnostic: nil
            )
        }
        let ok = path.withCString { cStr in
            engine_load_avpp(handle, cStr)
        }
        return Self.captureOutcome(ok: ok, handle: handle, fallbackContext: "engine_load_avpp")
    }

    func exportTimelapse(
        handleAddress: UInt,
        path: String,
        cancellationToken: ExportCancellationToken?,
        onProgress: (@Sendable (ExportProgressUpdate) -> Void)?
    ) async -> EngineFileIOOutcome {
        guard let handle = OpaquePointer(bitPattern: handleAddress) else {
            return EngineFileIOOutcome(
                result: .failure(.engineNotAttached(operation: StudioL10n.string("Exportar time-lapse"))),
                isPoisoned: false,
                isDeviceLost: false,
                gpuDiagnostic: nil
            )
        }
        let token = cancellationToken ?? ExportCancellationToken()
        let run = await withTaskCancellationHandler {
            await TimelapseExportRunner.runAsync(
                handleAddress: handleAddress,
                movieURL: URL(fileURLWithPath: path),
                cancellationToken: token,
                onProgress: onProgress
            )
        } onCancel: {
            token.cancel()
        }
        if run.wasCancelled {
            return EngineFileIOOutcome(
                result: .failure(.operationCancelled()),
                isPoisoned: engine_is_poisoned(handle),
                isDeviceLost: engine_is_device_lost(handle),
                gpuDiagnostic: nil
            )
        }
        if let encodeError = run.encodeError {
            return EngineFileIOOutcome(
                result: .failure(encodeError),
                isPoisoned: engine_is_poisoned(handle),
                isDeviceLost: engine_is_device_lost(handle),
                gpuDiagnostic: nil
            )
        }
        return Self.captureOutcome(ok: run.engineOK, handle: handle, fallbackContext: "engine_export_timelapse_frames")
    }

    func exportImage(handleAddress: UInt, path: String, formatFFI: UInt32) -> EngineFileIOOutcome {
        guard let handle = OpaquePointer(bitPattern: handleAddress) else {
            return EngineFileIOOutcome(
                result: .failure(.engineNotAttached(operation: StudioL10n.string("Exportar imagen"))),
                isPoisoned: false,
                isDeviceLost: false,
                gpuDiagnostic: nil
            )
        }
        let ok = path.withCString { cStr in
            engine_export_image(handle, cStr, formatFFI)
        }
        return Self.captureOutcome(ok: ok, handle: handle, fallbackContext: "engine_export_image")
    }

    /// Runs crash-safe atomic autosave entirely off the main thread: directory creation, Rust
    /// `.avpp` serialization into `tempURL`, atomic replace/move to `targetURL`, and directory `fsync`.
    func writeRecoveryAtomically(
        handleAddress: UInt,
        recoveryDirectory: URL,
        targetURL: URL,
        tempURL: URL
    ) -> EngineFileIOOutcome {
        guard let handle = OpaquePointer(bitPattern: handleAddress) else {
            return EngineFileIOOutcome(
                result: .failure(.engineNotAttached(operation: StudioL10n.string("Autoguardado"))),
                isPoisoned: false,
                isDeviceLost: false,
                gpuDiagnostic: nil
            )
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true)
        } catch {
            return EngineFileIOOutcome(
                result: .failure(EngineError(status: .ioError, diagnosticMessage: error.localizedDescription)),
                isPoisoned: engine_is_poisoned(handle),
                isDeviceLost: engine_is_device_lost(handle),
                gpuDiagnostic: EngineBridge.readLastGPUErrorMessage(handle: handle)
            )
        }

        try? fm.removeItem(at: tempURL)
        let ok = tempURL.path.withCString { cStr in
            engine_save_avpp(handle, cStr)
        }
        let writeOutcome = Self.captureOutcome(ok: ok, handle: handle, fallbackContext: "autosave engine_save_avpp")
        guard case .success = writeOutcome.result, fm.fileExists(atPath: tempURL.path) else {
            try? fm.removeItem(at: tempURL)
            if case .failure = writeOutcome.result {
                return writeOutcome
            }
            return EngineFileIOOutcome(
                result: .failure(
                    EngineError(
                        status: .ioError,
                        diagnosticMessage: StudioL10n.string("No se generó el archivo temporal de recuperación automática.")
                    )
                ),
                isPoisoned: writeOutcome.isPoisoned,
                isDeviceLost: writeOutcome.isDeviceLost,
                gpuDiagnostic: writeOutcome.gpuDiagnostic
            )
        }

        do {
            if fm.fileExists(atPath: targetURL.path) {
                _ = try fm.replaceItemAt(targetURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: targetURL)
            }
            Self.syncDirectory(recoveryDirectory)
            return writeOutcome
        } catch {
            try? fm.removeItem(at: tempURL)
            return EngineFileIOOutcome(
                result: .failure(EngineError(status: .ioError, diagnosticMessage: error.localizedDescription)),
                isPoisoned: writeOutcome.isPoisoned,
                isDeviceLost: writeOutcome.isDeviceLost,
                gpuDiagnostic: writeOutcome.gpuDiagnostic
            )
        }
    }

    private static func captureOutcome(
        ok: Bool,
        handle: OpaquePointer,
        fallbackContext: String
    ) -> EngineFileIOOutcome {
        let status = EngineStatusCode(ffiRawValue: engine_last_status())
        let message = EngineBridge.readLastErrorMessage()
        let poisoned = engine_is_poisoned(handle)
        let deviceLost = engine_is_device_lost(handle)
        let gpuMsg = EngineBridge.readLastGPUErrorMessage(handle: handle)

        if ok {
            return EngineFileIOOutcome(
                result: .success(()),
                isPoisoned: poisoned,
                isDeviceLost: deviceLost,
                gpuDiagnostic: gpuMsg
            )
        }

        let resolvedStatus: EngineStatusCode = if status != .ok {
            status
        } else if poisoned {
            .poisoned
        } else if deviceLost {
            .gpuError
        } else {
            .ioError
        }
        let error = EngineError(
            status: resolvedStatus,
            diagnosticMessage: message.isEmpty ? "\(fallbackContext) failed (\(resolvedStatus.localizedLabel))" : message,
            gpuDiagnosticMessage: gpuMsg,
            isPoisoned: poisoned,
            isDeviceLost: deviceLost
        )
        return EngineFileIOOutcome(
            result: .failure(error),
            isPoisoned: poisoned,
            isDeviceLost: deviceLost,
            gpuDiagnostic: gpuMsg
        )
    }

    private static func syncDirectory(_ directoryURL: URL) {
        let fd = open(directoryURL.path, O_RDONLY)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = fsync(fd)
    }
}

// MARK: - Handle Lifetime & Preallocated Stroke Ring Buffer

/// Non-isolated lifetime owner so `engine_destroy` runs deterministically even if
/// `EngineBridge` is deallocated without an explicit `shutdown()` call, while keeping
/// the backing `CAMetalLayer` strongly retained until after `engine_destroy` finishes.
private final class EngineHandleBox {
    var raw: OpaquePointer?
    private var retainedMetalLayer: CAMetalLayer?

    init(raw: OpaquePointer, metalLayer: CAMetalLayer? = nil) {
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
    public private(set) var count: Int = 0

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

// MARK: - EngineBridge

/// Clean `@MainActor` Swift 6 wrapper around the opaque Rust `AvppEngine` handle.
/// Enforces startup C ABI version compatibility, surfaces structured `EngineError` diagnostics,
/// monitors GPU device-lost / engine-poisoned health, and serializes heavy file I/O onto a
/// dedicated off-main-thread `EngineFileIOActor` using exclusive handle leasing.
@MainActor
public final class EngineBridge {
    /// Expected C ABI version compiled into `CAvppEngine/include/avpp_engine.h`.
    public nonisolated static let expectedABIVersion: UInt32 = UInt32(AVPP_ABI_VERSION)

    private var handleBox: EngineHandleBox?
    private var leasedHandleBox: EngineHandleBox?
    private var pendingShutdownAfterIO: Bool = false
    private let sampleRing = StrokeSampleRingBuffer()
    private let fileIOActor = EngineFileIOActor()
    private let abiVersionProvider: @Sendable () -> UInt32

    private weak var lastAttachedMetalLayer: CAMetalLayer?
    private var isHeadlessSession: Bool = false
    private var lastSurfaceWidth: UInt32 = 0
    private var lastSurfaceHeight: UInt32 = 0
    private var lastScaleFactor: Float = 2.0
    private var lastTelemetryCache = TelemetrySnapshot()
    private var hasReportedHealthFailure: Bool = false

    private nonisolated static let sharedDisplayP3ColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    /// True while a background file operation (`saveAvppAsync`, `loadAvppAsync`, `exportImageAsync`,
    /// or `writeRecoveryAtomicallyAsync`) holds exclusive ownership of the Rust engine handle.
    public private(set) var isPerformingBackgroundIO: Bool = false

    /// Non-nil when `engine_abi_version() != AVPP_ABI_VERSION` was detected at startup or attach.
    public private(set) var abiCompatibilityError: EngineError?

    /// Most recent structured `EngineError` captured across FFI calls on this bridge.
    public private(set) var lastError: EngineError?

    /// Invoked whenever any engine mutation invalidates the visible Metal canvas so
    /// `CanvasNSView` wakes its demand-driven `CADisplayLink` immediately.
    public var onCanvasNeedsRedraw: (() -> Void)?

    /// Invoked when background I/O starts (`true`, so `CanvasNSView` immediately pauses
    /// `CADisplayLink`) and when background I/O finishes and returns handle ownership (`false`).
    public var onBackgroundIOChanged: ((Bool) -> Void)?

    /// Invoked ONCE per unhealthy engine transition (GPU device lost, poisoned panic, or ABI mismatch)
    /// so `StudioModel` / `DocumentController` can alert the user with a recovery sheet.
    public var onEngineHealthFailure: ((EngineError) -> Void)?

    /// Active handle for synchronous `@MainActor` FFI calls (always `nil` while leased to background I/O).
    private var activeHandle: OpaquePointer? {
        isPerformingBackgroundIO ? nil : handleBox?.raw
    }

    /// Scoped internal access to the live opaque C engine handle for FFI contract tests.
    /// Returns `nil` when unattached or while leased to background I/O.
    internal func withActiveRawHandle<R>(_ body: (OpaquePointer) throws -> R) rethrows -> R? {
        guard let handle = activeHandle else { return nil }
        return try body(handle)
    }

    public var hasQueuedStrokeSamples: Bool {
        !sampleRing.isEmpty
    }

    public static var mixingTrayDimension: Int {
        Int(max(engine_mixing_tray_size(), 64))
    }

    /// Validates and snaps custom canvas dimensions (`[512, 8192]`, `64 px` multiple, `<= 4096` tiles).
    /// Returns `nil` when `width` or `height` cannot satisfy the engine tile budget.
    public nonisolated static func validateCustomCanvasDimensions(
        width: Int,
        height: Int
    ) -> (width: Int, height: Int)? {
        guard width > 0, height > 0,
              let w = UInt32(exactly: width),
              let h = UInt32(exactly: height) else {
            return nil
        }
        var snappedW: UInt32 = 0
        var snappedH: UInt32 = 0
        guard engine_validate_custom_canvas_dims(w, h, &snappedW, &snappedH) else {
            return nil
        }
        return (Int(snappedW), Int(snappedH))
    }

    public func validateCustomCanvasDimensions(
        width: Int,
        height: Int
    ) -> (width: Int, height: Int)? {
        Self.validateCustomCanvasDimensions(width: width, height: height)
    }

    public static func mixingTrayBrushRadiusNorm(
        pressure: Float,
        mode: MixingTrayModeChoice
    ) -> Float {
        engine_mixing_tray_brush_radius_norm(pressure, mode.ffiValue)
    }

    /// Queries the compiled Rust library's runtime C ABI version (`engine_abi_version()`).
    public nonisolated static func runtimeABIVersion() -> UInt32 {
        engine_abi_version()
    }

    /// Validates that the linked Rust C ABI version matches `AVPP_ABI_VERSION`.
    public nonisolated static func verifyABICompatibility(
        expected: UInt32 = expectedABIVersion,
        actual: UInt32? = nil
    ) -> Result<Void, EngineError> {
        let resolvedActual = actual ?? runtimeABIVersion()
        guard resolvedActual == expected else {
            return .failure(.abiMismatch(expected: expected, actual: resolvedActual))
        }
        return .success(())
    }

    /// Reads the current calling thread's last `AvppStatus` code (`engine_last_status()`).
    public nonisolated static func readLastStatus() -> EngineStatusCode {
        EngineStatusCode(ffiRawValue: engine_last_status())
    }

    /// Reads the current calling thread's real UTF-8 Rust diagnostic string (`engine_last_error_message`).
    public nonisolated static func readLastErrorMessage() -> String {
        let needed = Int(engine_last_error_message(nil, 0))
        guard needed > 1 else { return "" }
        var buffer = [CChar](repeating: 0, count: needed)
        _ = buffer.withUnsafeMutableBufferPointer { ptr in
            engine_last_error_message(ptr.baseAddress, UInt(ptr.count))
        }
        return decodeNullTerminatedCChars(buffer)
    }

    /// Reads the most recent uncaptured wgpu GPU error or device-lost diagnostic for `handle`.
    fileprivate nonisolated static func readLastGPUErrorMessage(handle: OpaquePointer?) -> String? {
        guard let handle else { return nil }
        let needed = Int(engine_last_gpu_error(handle, nil, 0))
        guard needed > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: needed)
        _ = buffer.withUnsafeMutableBufferPointer { ptr in
            engine_last_gpu_error(handle, ptr.baseAddress, UInt(ptr.count))
        }
        let decoded = decodeNullTerminatedCChars(buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        return decoded.isEmpty ? nil : decoded
    }

    private nonisolated static func decodeNullTerminatedCChars(_ chars: [CChar]) -> String {
        let utf8Bytes = chars.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: utf8Bytes, as: UTF8.self)
    }

    public init(abiVersionProvider: @escaping @Sendable () -> UInt32 = { engine_abi_version() }) {
        self.abiVersionProvider = abiVersionProvider
        let runtimeVersion = abiVersionProvider()
        if case .failure(let error) = Self.verifyABICompatibility(
            expected: Self.expectedABIVersion,
            actual: runtimeVersion
        ) {
            self.abiCompatibilityError = error
            self.lastError = error
            engineLogger.fault("\(error.userFacingDiagnosticDetail, privacy: .public)")
        }
    }

    public var isAttached: Bool {
        (handleBox?.raw != nil) || (leasedHandleBox?.raw != nil)
    }

    public var isPoisoned: Bool {
        guard let handle = activeHandle else { return false }
        return engine_is_poisoned(handle)
    }

    public var isDeviceLost: Bool {
        guard let handle = activeHandle else { return false }
        return engine_is_device_lost(handle)
    }

    public func lastGPUErrorMessage() -> String? {
        Self.readLastGPUErrorMessage(handle: activeHandle)
    }

    /// Captures a structured `EngineError` from the calling thread's FFI diagnostics and active handle.
    @discardableResult
    public func captureLastError(fallbackStatus: EngineStatusCode = .ioError, fallbackMessage: String? = nil) -> EngineError {
        let status = Self.readLastStatus()
        let rawMessage = Self.readLastErrorMessage()
        let poisoned = isPoisoned
        let deviceLost = isDeviceLost
        let gpuMsg = lastGPUErrorMessage()

        let resolvedStatus: EngineStatusCode = if status != .ok {
            status
        } else if poisoned {
            .poisoned
        } else if deviceLost {
            .gpuError
        } else {
            fallbackStatus
        }

        let resolvedMessage: String = if !rawMessage.isEmpty {
            rawMessage
        } else if let gpuMsg, !gpuMsg.isEmpty {
            gpuMsg
        } else if let fallbackMessage, !fallbackMessage.isEmpty {
            fallbackMessage
        } else {
            resolvedStatus.localizedLabel
        }

        let error = EngineError(
            status: resolvedStatus,
            diagnosticMessage: resolvedMessage,
            gpuDiagnosticMessage: gpuMsg,
            isPoisoned: poisoned,
            isDeviceLost: deviceLost
        )
        lastError = error
        if error.requiresEngineRecreation {
            reportHealthFailureOnce(error)
        }
        return error
    }

    private func reportHealthFailureOnce(_ error: EngineError) {
        guard !hasReportedHealthFailure else { return }
        hasReportedHealthFailure = true
        lastError = error
        engineLogger.error("Engine health failure: \(error.userFacingDiagnosticDetail, privacy: .public)")
        onEngineHealthFailure?(error)
    }

    /// Checks live GPU device-lost / panic-poisoned state on the active handle and reports once if unhealthy.
    @discardableResult
    public func inspectEngineHealth() -> EngineError? {
        guard let handle = activeHandle else { return nil }
        let poisoned = engine_is_poisoned(handle)
        let deviceLost = engine_is_device_lost(handle)
        guard poisoned || deviceLost else { return nil }

        let gpuMsg = Self.readLastGPUErrorMessage(handle: handle)
        let lastMsg = Self.readLastErrorMessage()
        let diag: String = if let gpuMsg, !gpuMsg.isEmpty {
            gpuMsg
        } else if !lastMsg.isEmpty {
            lastMsg
        } else if deviceLost {
            StudioL10n.string("El dispositivo Metal/wgpu dejó de responder.")
        } else {
            StudioL10n.string("El motor Rust entró en estado envenenado tras un pánico capturado en FFI.")
        }

        let error = EngineError(
            status: poisoned ? .poisoned : .gpuError,
            diagnosticMessage: diag,
            gpuDiagnosticMessage: gpuMsg,
            isPoisoned: poisoned,
            isDeviceLost: deviceLost
        )
        reportHealthFailureOnce(error)
        return error
    }

    @discardableResult
    public func attach(
        metalLayer: CAMetalLayer,
        surfaceWidth: UInt32,
        surfaceHeight: UInt32,
        scaleFactor: Float,
        canvasPreset: CanvasPresetChoice
    ) -> Bool {
        if case .failure = attachWithResult(
            metalLayer: metalLayer,
            surfaceWidth: surfaceWidth,
            surfaceHeight: surfaceHeight,
            scaleFactor: scaleFactor,
            canvasPreset: canvasPreset
        ) {
            return false
        }
        return true
    }

    /// Attaches a fresh Rust Metal engine to `metalLayer`, verifying C ABI version compatibility first
    /// and returning a typed `EngineError` on failure.
    public func attachWithResult(
        metalLayer: CAMetalLayer,
        surfaceWidth: UInt32,
        surfaceHeight: UInt32,
        scaleFactor: Float,
        canvasPreset: CanvasPresetChoice
    ) -> Result<Void, EngineError> {
        let runtimeVersion = abiVersionProvider()
        if case .failure(let abiError) = Self.verifyABICompatibility(
            expected: Self.expectedABIVersion,
            actual: runtimeVersion
        ) {
            abiCompatibilityError = abiError
            reportHealthFailureOnce(abiError)
            return .failure(abiError)
        }
        abiCompatibilityError = nil

        lastAttachedMetalLayer = metalLayer
        isHeadlessSession = false
        lastSurfaceWidth = max(surfaceWidth, 1)
        lastSurfaceHeight = max(surfaceHeight, 1)
        lastScaleFactor = max(scaleFactor, 1.0)

        shutdown()
        let layerPtr = Unmanaged.passUnretained(metalLayer).toOpaque()
        let raw: OpaquePointer?
        if case .custom(let width, let height) = canvasPreset {
            guard let cw = UInt32(exactly: width),
                  let ch = UInt32(exactly: height),
                  cw > 0, ch > 0 else {
                let error = EngineError(
                    status: .invalidArgument,
                    diagnosticMessage: "Invalid custom canvas dimensions \(width)x\(height)"
                )
                lastError = error
                reportHealthFailureOnce(error)
                return .failure(error)
            }
            raw = engine_create_metal_custom(
                layerPtr,
                lastSurfaceWidth,
                lastSurfaceHeight,
                lastScaleFactor,
                cw,
                ch
            )
        } else {
            raw = engine_create_metal(
                layerPtr,
                lastSurfaceWidth,
                lastSurfaceHeight,
                lastScaleFactor,
                canvasPreset.ffiValue
            )
        }
        guard let raw else {
            let error = captureLastError(
                fallbackStatus: .gpuError,
                fallbackMessage: "engine_create_metal returned null for \(lastSurfaceWidth)x\(lastSurfaceHeight)"
            )
            engineLogger.error("engine_create_metal failed: \(error.userFacingDiagnosticDetail, privacy: .public)")
            reportHealthFailureOnce(error)
            return .failure(error)
        }

        handleBox = EngineHandleBox(raw: raw, metalLayer: metalLayer)
        hasReportedHealthFailure = false
        lastError = nil
        engineLogger.info("Attached Rust watercolor engine (\(self.lastSurfaceWidth, privacy: .public)x\(self.lastSurfaceHeight, privacy: .public) @ \(self.lastScaleFactor, privacy: .public)x)")
        return .success(())
    }

    /// Attaches a real GPU-backed headless Rust engine without requiring a live `CAMetalLayer`
    /// or `NSWindow` (used by automated integration tests and headless document workflows).
    @discardableResult
    public func attachHeadless(canvasPreset: CanvasPresetChoice = .preset2K) -> Bool {
        if case .failure = attachHeadlessWithResult(canvasPreset: canvasPreset) {
            return false
        }
        return true
    }

    /// Attaches a fresh headless GPU Rust engine via `engine_create_headless`, verifying C ABI
    /// version compatibility first and returning a typed `EngineError` on failure.
    public func attachHeadlessWithResult(
        canvasPreset: CanvasPresetChoice = .preset2K
    ) -> Result<Void, EngineError> {
        guard !isPerformingBackgroundIO else {
            let err = EngineError.operationAlreadyInProgress()
            lastError = err
            return .failure(err)
        }
        let runtimeVersion = abiVersionProvider()
        if case .failure(let abiError) = Self.verifyABICompatibility(
            expected: Self.expectedABIVersion,
            actual: runtimeVersion
        ) {
            abiCompatibilityError = abiError
            reportHealthFailureOnce(abiError)
            return .failure(abiError)
        }
        abiCompatibilityError = nil

        lastAttachedMetalLayer = nil
        isHeadlessSession = true

        shutdown()
        let raw: OpaquePointer?
        if case .custom(let width, let height) = canvasPreset {
            guard let cw = UInt32(exactly: width),
                  let ch = UInt32(exactly: height),
                  cw > 0, ch > 0 else {
                let error = EngineError(
                    status: .invalidArgument,
                    diagnosticMessage: "Invalid custom canvas dimensions \(width)x\(height)"
                )
                lastError = error
                reportHealthFailureOnce(error)
                return .failure(error)
            }
            raw = engine_create_headless_custom(cw, ch)
        } else {
            raw = engine_create_headless(canvasPreset.ffiValue)
        }
        guard let raw else {
            let error = captureLastError(
                fallbackStatus: .gpuError,
                fallbackMessage: "engine_create_headless returned null for preset \(canvasPreset.detailLabel)"
            )
            engineLogger.error("engine_create_headless failed: \(error.userFacingDiagnosticDetail, privacy: .public)")
            reportHealthFailureOnce(error)
            return .failure(error)
        }

        handleBox = EngineHandleBox(raw: raw, metalLayer: nil)
        hasReportedHealthFailure = false
        lastError = nil
        engineLogger.info("Attached headless Rust watercolor engine (preset=\(canvasPreset.rawValue, privacy: .public))")
        return .success(())
    }

    /// Non-blocking off-main-thread headless GPU engine initialization via `engine_create_headless`,
    /// keeping `@MainActor` responsive while Metal pipelines compile.
    public func attachHeadlessAsync(
        canvasPreset: CanvasPresetChoice = .preset2K
    ) async -> Result<Void, EngineError> {
        guard !isPerformingBackgroundIO else {
            let err = EngineError.operationAlreadyInProgress()
            lastError = err
            return .failure(err)
        }
        let runtimeVersion = abiVersionProvider()
        if case .failure(let abiError) = Self.verifyABICompatibility(
            expected: Self.expectedABIVersion,
            actual: runtimeVersion
        ) {
            abiCompatibilityError = abiError
            reportHealthFailureOnce(abiError)
            return .failure(abiError)
        }
        abiCompatibilityError = nil

        lastAttachedMetalLayer = nil
        isHeadlessSession = true

        let spec: HeadlessCanvasSpec
        if case .custom(let width, let height) = canvasPreset {
            guard let cw = UInt32(exactly: width),
                  let ch = UInt32(exactly: height),
                  cw > 0, ch > 0 else {
                let error = EngineError(
                    status: .invalidArgument,
                    diagnosticMessage: "Invalid custom canvas dimensions \(width)x\(height)"
                )
                lastError = error
                reportHealthFailureOnce(error)
                return .failure(error)
            }
            spec = .custom(width: cw, height: ch)
        } else {
            spec = .preset(canvasPreset.ffiValue)
        }

        shutdown()
        isPerformingBackgroundIO = true
        let actor = fileIOActor
        let outcome = await actor.createHeadless(spec: spec)
        isPerformingBackgroundIO = false

        switch outcome.result {
        case .failure(let error):
            engineLogger.error("engine_create_headless failed: \(error.userFacingDiagnosticDetail, privacy: .public)")
            reportHealthFailureOnce(error)
            return .failure(error)
        case .success(let address):
            guard let raw = OpaquePointer(bitPattern: address) else {
                let error = EngineError(
                    status: .gpuError,
                    diagnosticMessage: "engine_create_headless returned invalid null handle address"
                )
                reportHealthFailureOnce(error)
                return .failure(error)
            }
            if pendingShutdownAfterIO {
                pendingShutdownAfterIO = false
                engine_destroy(raw)
                return .success(())
            }
            handleBox = EngineHandleBox(raw: raw, metalLayer: nil)
            hasReportedHealthFailure = false
            lastError = nil
            engineLogger.info("Attached headless Rust watercolor engine async (preset=\(canvasPreset.rawValue, privacy: .public))")
            return .success(())
        }
    }

    /// Recreates the underlying Rust Metal or headless engine on the previously attached configuration
    /// (used for recovery after GPU device loss or engine poisoning).
    public func recreateAttachedEngine(canvasPreset: CanvasPresetChoice) -> Result<Void, EngineError> {
        guard !isPerformingBackgroundIO else {
            return .failure(.operationAlreadyInProgress())
        }
        if isHeadlessSession && lastAttachedMetalLayer == nil {
            return attachHeadlessWithResult(canvasPreset: canvasPreset)
        }
        guard let metalLayer = lastAttachedMetalLayer else {
            let error = EngineError(
                status: .gpuError,
                diagnosticMessage: StudioL10n.string("No hay una superficie Metal activa disponible para recrear el motor gráfico.")
            )
            lastError = error
            return .failure(error)
        }
        return attachWithResult(
            metalLayer: metalLayer,
            surfaceWidth: max(lastSurfaceWidth, 1),
            surfaceHeight: max(lastSurfaceHeight, 1),
            scaleFactor: max(lastScaleFactor, 1.0),
            canvasPreset: canvasPreset
        )
    }

    public func shutdown() {
        sampleRing.clear()
        if isPerformingBackgroundIO {
            pendingShutdownAfterIO = true
            return
        }
        handleBox?.destroyNow()
        handleBox = nil
    }

    // MARK: - Surface & Viewport

    public func resizeSurface(width: UInt32, height: UInt32, scaleFactor: Float) {
        let clampedW = max(width, 1)
        let clampedH = max(height, 1)
        let clampedScale = max(scaleFactor, 1.0)
        lastSurfaceWidth = clampedW
        lastSurfaceHeight = clampedH
        lastScaleFactor = clampedScale
        guard let handle = activeHandle else { return }
        engine_resize_surface(handle, clampedW, clampedH, clampedScale)
        onCanvasNeedsRedraw?()
    }

    @discardableResult
    public func setCanvasPreset(_ preset: CanvasPresetChoice) -> Bool {
        guard let handle = activeHandle else {
            lastError = .engineNotAttached(operation: StudioL10n.string("Formato del pliego"))
            return false
        }
        if case .custom(let width, let height) = preset {
            guard let cw = UInt32(exactly: width),
                  let ch = UInt32(exactly: height),
                  cw > 0, ch > 0 else {
                lastError = EngineError(
                    status: .invalidArgument,
                    diagnosticMessage: "Invalid custom canvas dimensions \(width)x\(height)"
                )
                return false
            }
            let ok = engine_set_canvas_preset_custom(handle, cw, ch)
            if ok {
                sampleRing.clear()
                onCanvasNeedsRedraw?()
            } else {
                _ = captureLastError(fallbackStatus: .invalidArgument)
            }
            return ok
        }
        sampleRing.clear()
        engine_set_canvas_preset(handle, preset.ffiValue)
        onCanvasNeedsRedraw?()
        return true
    }

    public func setViewport(_ camera: ViewportCamera) {
        guard let handle = activeHandle else { return }
        engine_set_viewport(handle, camera.ffiState)
        onCanvasNeedsRedraw?()
    }

    public func setViewportSafeInsets(_ insets: ViewportSafeInsetsModel) {
        guard let handle = activeHandle else { return }
        engine_set_viewport_safe_insets(handle, insets.ffiValue)
        onCanvasNeedsRedraw?()
    }

    public func setBrushDynamics(_ dynamics: BrushDynamicsModel) {
        guard let handle = activeHandle else { return }
        engine_set_brush_dynamics(handle, dynamics.ffiValue)
    }

    public func brushDynamics() -> BrushDynamicsModel {
        guard let handle = activeHandle else { return .default }
        return BrushDynamicsModel(cValue: engine_get_brush_dynamics(handle))
    }

    public func depositPigmentOnTray(
        slot: UInt32,
        x: Float,
        y: Float,
        water: Float,
        load: Float
    ) {
        guard let handle = activeHandle else { return }
        engine_deposit_pigment_on_tray(handle, slot, x, y, water, load)
    }

    public func setStudioTheme(_ theme: StudioThemeChoice) {
        guard let handle = activeHandle else { return }
        engine_set_studio_theme(handle, theme.ffiValue)
        onCanvasNeedsRedraw?()
    }

    public func setRenderMode(moistureMap: Bool) {
        guard let handle = activeHandle else { return }
        let mode = moistureMap
            ? UInt32(AvppRenderMode_MoistureMap.rawValue)
            : UInt32(AvppRenderMode_StudioPaper.rawValue)
        engine_set_render_mode(handle, mode)
        onCanvasNeedsRedraw?()
    }

    // MARK: - Tools, Pigments & Recipes

    public func setTool(_ tool: ToolChoice) {
        guard let handle = activeHandle else { return }
        engine_set_tool(handle, tool.ffiValue)
    }

    public func setPigmentIndex(_ index: UInt32) {
        guard let handle = activeHandle else { return }
        engine_set_pigment(handle, index)
    }

    public func setPigmentRecipe(_ recipe: PigmentRecipeModel) {
        guard let handle = activeHandle else { return }
        engine_set_pigment_recipe(handle, recipe.ffiValue)
    }

    public func activePigmentRecipe() -> PigmentRecipeModel {
        guard let handle = activeHandle else { return .single(slot: 0, water: 0.65, load: 0.72) }
        return PigmentRecipeModel(cValue: engine_get_pigment_recipe(handle))
    }

    /// Transfer-encoded Display P3 colors for `recipes`, evaluated with the engine's exact spectral
    /// Kubelka-Munk preview (identical to what the brush paints and to telemetry). Returns `nil` when
    /// the engine is unattached or leased so callers can fall back to an approximation.
    public func previewRecipesDisplayP3(_ recipes: [PigmentRecipeModel]) -> [(r: Float, g: Float, b: Float)]? {
        guard let handle = activeHandle else { return nil }
        if recipes.isEmpty { return [] }
        let cRecipes = recipes.map(\.ffiValue)
        var out = [Float](repeating: 0, count: recipes.count * 3)
        let ok = cRecipes.withUnsafeBufferPointer { input in
            out.withUnsafeMutableBufferPointer { output in
                engine_preview_recipes_p3(handle, input.baseAddress, UInt(input.count), output.baseAddress)
            }
        }
        guard ok else { return nil }
        return (0..<recipes.count).map { i in (out[i * 3], out[i * 3 + 1], out[i * 3 + 2]) }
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
        guard let handle = activeHandle else { return false }
        let ok = name.withCString { cStr in
            engine_set_custom_pigment(handle, slot, r, g, b, opacity.ffiValue, cStr)
        }
        if ok {
            onCanvasNeedsRedraw?()
        } else {
            _ = captureLastError(fallbackStatus: .invalidArgument)
        }
        return ok
    }

    /// Queries one custom document pigment slot (`14` or `15`) from the live Rust engine.
    /// Returns `nil` when the slot is undefined, out of range, or the engine is not attached/leased.
    public func customPigment(at slot: Int) -> PigmentMetadata? {
        guard slot == 14 || slot == 15, !isPerformingBackgroundIO, let handle = activeHandle else {
            return nil
        }
        var meta = AvppCustomPigmentMetaC()
        let ok = engine_get_custom_pigment(handle, UInt32(slot), &meta)
        guard ok, meta.defined else { return nil }

        let decodedName = withUnsafeBytes(of: meta.name) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        let slotNumber = slot - 13
        let trimmed = decodedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultRustName = "Personalizado \(slotNumber)"
        let defaultEsName = "Tono personal \(slotNumber)"
        let defaultLocalizedName = StudioL10n.string("Tono personal \(slotNumber)")
        let hasUserAssignedName = !trimmed.isEmpty
            && trimmed != defaultRustName
            && trimmed != defaultEsName
            && trimmed != defaultLocalizedName
            && trimmed != "Personalizado"
        let finalName = trimmed.isEmpty ? defaultLocalizedName : trimmed
        let opacity = CustomOpacityChoice(rawValue: meta.opacity) ?? .semiOpaque

        return PigmentMetadata(
            id: slot,
            name: finalName,
            code: "P\(slotNumber)",
            previewR: meta.preview_r.isFinite ? min(max(meta.preview_r, 0), 1) : 0.5,
            previewG: meta.preview_g.isFinite ? min(max(meta.preview_g, 0), 1) : 0.5,
            previewB: meta.preview_b.isFinite ? min(max(meta.preview_b, 0), 1) : 0.5,
            granulation: meta.granulation.isFinite ? min(max(meta.granulation, 0), 1) : 0.22,
            staining: meta.staining.isFinite ? min(max(meta.staining, 0), 1) : 0.55,
            transparency: meta.transparency.isFinite ? min(max(meta.transparency, 0), 1) : 0.5,
            isCustom: true,
            customOpacity: opacity,
            hasUserAssignedName: hasUserAssignedName
        )
    }

    /// Queries both custom document pigment slots (`14` and `15`) currently defined in the Rust engine.
    public func customPigments() -> [Int: PigmentMetadata] {
        var result: [Int: PigmentMetadata] = [:]
        for slot in [14, 15] {
            if let meta = customPigment(at: slot) {
                result[slot] = meta
            }
        }
        return result
    }

    public func rinseBrush() {
        guard let handle = activeHandle else { return }
        engine_rinse_brush(handle)
    }

    public func setBrushSize(_ sizePx: Float) {
        guard let handle = activeHandle else { return }
        engine_set_brush_size(handle, sizePx)
    }

    public func setBrushWater(_ water: Float) {
        guard let handle = activeHandle else { return }
        engine_set_brush_water(handle, water)
    }

    public func setBrushLoad(_ load: Float) {
        guard let handle = activeHandle else { return }
        engine_set_brush_load(handle, load)
    }

    // MARK: - Input Curves, Support & Physics

    public func setStabilization(_ mode: StabilizationChoice) {
        guard let handle = activeHandle else { return }
        engine_set_stabilization(handle, mode.ffiValue)
    }

    public func setPressurePreset(_ preset: PressurePresetChoice) {
        guard let handle = activeHandle else { return }
        engine_set_pressure_preset(handle, preset.ffiValue)
    }

    public func setPressureSpline(_ spline: PressureSplineState) {
        guard let handle = activeHandle else { return }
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
        guard let handle = activeHandle else { return }
        engine_set_support(handle, kind.ffiValue, warmth)
        onCanvasNeedsRedraw?()
    }

    public func supportKind() -> SupportKindChoice {
        guard let handle = activeHandle else { return .coldPress }
        return SupportKindChoice(ffiRawValue: engine_get_support_kind(handle))
    }

    public func supportWarmth() -> Float {
        guard let handle = activeHandle else { return 0.35 }
        return engine_get_support_warmth(handle)
    }

    public func setGravity(x: Float, y: Float) {
        guard let handle = activeHandle else { return }
        engine_set_gravity(handle, x, y)
        onCanvasNeedsRedraw?()
    }

    public func setSymmetry(_ symmetry: StrokeSymmetryChoice) {
        guard let handle = activeHandle else { return }
        engine_set_symmetry(handle, symmetry.ffiMode, UInt32(symmetry.radialSegments))
    }

    public func setDryingPaused(_ paused: Bool) {
        guard let handle = activeHandle else { return }
        engine_set_drying_paused(handle, paused)
        onCanvasNeedsRedraw?()
    }

    public func setDryingSpeed(_ speed: Float) {
        guard let handle = activeHandle else { return }
        engine_set_drying_speed(handle, speed)
        onCanvasNeedsRedraw?()
    }

    // MARK: - Stroke Samples & Canvas Actions

    public func enqueueStrokeSample(_ sample: StrokeSampleC) {
        if sampleRing.isFull {
            if activeHandle == nil && isPerformingBackgroundIO {
                // Engine leased to background I/O: never overwrite buffered samples of an
                // in-flight stroke; keep them losslessly until the lease returns.
                leaseOverflowSamples.append(sample)
                return
            }
            drainStrokeSamples()
        }
        sampleRing.append(sample)
        onCanvasNeedsRedraw?()
    }

    /// Samples received while the ring was full during a background-I/O lease (drained after the ring).
    private var leaseOverflowSamples: [StrokeSampleC] = []

    /// Samples currently buffered while the engine is leased (ring + overflow); exposed for tests.
    public var bufferedStrokeSampleCount: Int { sampleRing.count + leaseOverflowSamples.count }

    public func drainStrokeSamples() {
        guard let handle = activeHandle else {
            if !isPerformingBackgroundIO {
                sampleRing.clear()
            }
            return
        }
        sampleRing.drain { ptr, count in
            engine_push_stroke_samples(handle, ptr, UInt(count))
        }
        if !leaseOverflowSamples.isEmpty {
            leaseOverflowSamples.withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress {
                    engine_push_stroke_samples(handle, base, UInt(buf.count))
                }
            }
            leaseOverflowSamples.removeAll(keepingCapacity: false)
        }
    }

    public func wetEntireSupport(amount: Float) {
        guard let handle = activeHandle else { return }
        engine_wet_entire_support(handle, amount)
        onCanvasNeedsRedraw?()
    }

    @discardableResult
    public func dryInstantly() -> Bool {
        guard !isPerformingBackgroundIO else {
            lastError = .operationAlreadyInProgress()
            return false
        }
        guard let handle = activeHandle else {
            lastError = .engineNotAttached(operation: StudioL10n.string("Secado instantáneo"))
            return false
        }
        engine_dry_instantly(handle)
        if engine_is_poisoned(handle) || engine_is_device_lost(handle) {
            _ = captureLastError(fallbackStatus: .gpuError)
            return false
        }
        onCanvasNeedsRedraw?()
        return true
    }

    public func clearCanvas() {
        guard let handle = activeHandle else { return }
        sampleRing.clear()
        engine_clear_canvas(handle)
        onCanvasNeedsRedraw?()
    }

    // MARK: - Layers

    public func layerCount() -> UInt32 {
        guard let handle = activeHandle else { return 0 }
        return engine_layer_count(handle)
    }

    public func activeLayerIndex() -> UInt32 {
        guard let handle = activeHandle else { return 0 }
        return engine_active_layer_index(handle)
    }

    public func layerInfo(at index: UInt32) -> LayerItem? {
        guard let handle = activeHandle else { return nil }
        let c = engine_get_layer_info(handle, index)
        return LayerItem(index: Int(index), cValue: c)
    }

    @discardableResult
    public func addLayer(name: String) -> UInt32 {
        guard let handle = activeHandle else { return UInt32.max }
        let idx = name.withCString { cStr in
            engine_add_layer(handle, cStr)
        }
        if idx == UInt32.max {
            _ = captureLastError(fallbackStatus: .gpuError)
        } else {
            onCanvasNeedsRedraw?()
        }
        return idx
    }

    @discardableResult
    public func duplicateLayer(at index: UInt32) -> Int32 {
        guard let handle = activeHandle else { return -1 }
        let idx = engine_duplicate_layer(handle, index)
        if idx >= 0 {
            onCanvasNeedsRedraw?()
        } else {
            _ = captureLastError(fallbackStatus: .gpuError)
        }
        return idx
    }

    @discardableResult
    public func deleteLayer(at index: UInt32) -> Bool {
        guard let handle = activeHandle else { return false }
        let ok = engine_delete_layer(handle, index)
        if ok { onCanvasNeedsRedraw?() }
        return ok
    }

    @discardableResult
    public func selectLayer(at index: UInt32) -> Bool {
        guard let handle = activeHandle else { return false }
        let ok = engine_select_layer(handle, index)
        if ok { onCanvasNeedsRedraw?() }
        return ok
    }

    @discardableResult
    public func moveLayer(from: UInt32, to: UInt32) -> Bool {
        guard let handle = activeHandle else { return false }
        let ok = engine_move_layer(handle, from, to)
        if ok { onCanvasNeedsRedraw?() }
        return ok
    }

    public func setLayerVisibility(at index: UInt32, visible: Bool) {
        guard let handle = activeHandle else { return }
        engine_set_layer_visibility(handle, index, visible)
        onCanvasNeedsRedraw?()
    }

    public func setLayerOpacity(at index: UInt32, opacity: Float) {
        guard let handle = activeHandle else { return }
        engine_set_layer_opacity(handle, index, opacity)
        onCanvasNeedsRedraw?()
    }

    public func setLayerLocked(at index: UInt32, locked: Bool) {
        guard let handle = activeHandle else { return }
        engine_set_layer_locked(handle, index, locked)
    }

    @discardableResult
    public func setLayerBlendMode(at index: UInt32, mode: LayerBlendModeChoice) -> Bool {
        guard let handle = activeHandle else { return false }
        let ok = engine_set_layer_blend_mode(handle, index, mode.ffiValue)
        if ok { onCanvasNeedsRedraw?() }
        return ok
    }

    public func renameLayer(at index: UInt32, name: String) {
        guard let handle = activeHandle else { return }
        name.withCString { cStr in
            engine_rename_layer(handle, index, cStr)
        }
    }

    @discardableResult
    public func mergeLayerDown(at index: UInt32) -> Bool {
        guard let handle = activeHandle else { return false }
        let ok = engine_merge_layer_down(handle, index)
        if ok {
            onCanvasNeedsRedraw?()
        } else {
            _ = captureLastError(fallbackStatus: .gpuError)
        }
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
        guard let handle = activeHandle else { return }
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
        guard let handle = activeHandle else { return }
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
        guard let handle = activeHandle else { return nil }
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
        guard let handle = activeHandle else { return .cleanWater() }
        return PigmentRecipeModel(cValue: engine_sample_mixing_tray(handle, x, y))
    }

    public func clearMixingTray() {
        guard let handle = activeHandle else { return }
        engine_clear_mixing_tray(handle)
    }

    public func renderMixingTrayImage() -> CGImage? {
        guard let handle = activeHandle else { return nil }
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
        guard let handle = activeHandle else {
            return SampledRecipeResultModel(cValue: AvppSampledRecipeC())
        }
        return SampledRecipeResultModel(cValue: engine_sample_canvas_physical(handle, x, y))
    }

    /// Performs physical canvas sampling while propagating real lease/unattached/FFI errors instead
    /// of silently returning a fabricated default recipe.
    public func sampleCanvasPhysicalWithResult(x: Float, y: Float) -> Result<SampledRecipeResultModel, EngineError> {
        guard !isPerformingBackgroundIO else {
            let err = EngineError.operationAlreadyInProgress()
            lastError = err
            return .failure(err)
        }
        guard let handle = activeHandle else {
            let err = EngineError.engineNotAttached(operation: StudioL10n.string("Muestreo físico"))
            lastError = err
            return .failure(err)
        }
        let raw = engine_sample_canvas_physical(handle, x, y)
        let status = Self.readLastStatus()
        if status != .ok {
            let err = captureLastError(fallbackStatus: status)
            return .failure(err)
        }
        return .success(SampledRecipeResultModel(cValue: raw))
    }

    // MARK: - Undo / Redo & Documents (Sync + Non-Blocking Off-Main-Thread Async)

    @discardableResult
    public func undo() -> Bool {
        guard let handle = activeHandle else { return false }
        let ok = engine_undo(handle)
        if ok {
            onCanvasNeedsRedraw?()
        } else {
            let status = Self.readLastStatus()
            if status != .ok {
                _ = captureLastError(fallbackStatus: status)
            }
        }
        return ok
    }

    @discardableResult
    public func redo() -> Bool {
        guard let handle = activeHandle else { return false }
        let ok = engine_redo(handle)
        if ok {
            onCanvasNeedsRedraw?()
        } else {
            let status = Self.readLastStatus()
            if status != .ok {
                _ = captureLastError(fallbackStatus: status)
            }
        }
        return ok
    }

    @discardableResult
    public func newDocument(preset: CanvasPresetChoice, support: SupportKindChoice, warmth: Float) -> Bool {
        guard let handle = activeHandle else {
            lastError = .engineNotAttached(operation: StudioL10n.string("Nuevo pliego"))
            return false
        }
        if case .custom(let width, let height) = preset {
            guard let cw = UInt32(exactly: width),
                  let ch = UInt32(exactly: height),
                  cw > 0, ch > 0 else {
                lastError = EngineError(
                    status: .invalidArgument,
                    diagnosticMessage: "Invalid custom canvas dimensions \(width)x\(height)"
                )
                return false
            }
            let ok = engine_new_document_custom(handle, cw, ch, support.ffiValue, warmth)
            if ok {
                sampleRing.clear()
                onCanvasNeedsRedraw?()
            } else {
                _ = captureLastError(fallbackStatus: .invalidArgument)
            }
            return ok
        }
        sampleRing.clear()
        engine_new_document(handle, preset.ffiValue, support.ffiValue, warmth)
        let status = Self.readLastStatus()
        if status != .ok {
            _ = captureLastError(fallbackStatus: status)
            return false
        }
        onCanvasNeedsRedraw?()
        return true
    }

    @discardableResult
    public func saveAvpp(path: String) -> Bool {
        if case .success = saveAvppWithResult(path: path) {
            return true
        }
        return false
    }

    public func saveAvppWithResult(path: String) -> Result<Void, EngineError> {
        guard !isPerformingBackgroundIO else {
            return .failure(.operationAlreadyInProgress())
        }
        guard let handle = activeHandle else {
            let error = EngineError.engineNotAttached(operation: StudioL10n.string("Guardar obra"))
            lastError = error
            return .failure(error)
        }
        drainStrokeSamples()
        let ok = path.withCString { cStr in
            engine_save_avpp(handle, cStr)
        }
        if ok {
            return .success(())
        }
        return .failure(captureLastError(fallbackStatus: .ioError))
    }

    @discardableResult
    public func loadAvpp(path: String) -> Bool {
        if case .success = loadAvppWithResult(path: path) {
            return true
        }
        return false
    }

    public func loadAvppWithResult(path: String) -> Result<Void, EngineError> {
        guard !isPerformingBackgroundIO else {
            return .failure(.operationAlreadyInProgress())
        }
        guard let handle = activeHandle else {
            let error = EngineError.engineNotAttached(operation: StudioL10n.string("Abrir obra"))
            lastError = error
            return .failure(error)
        }
        sampleRing.clear()
        let ok = path.withCString { cStr in
            engine_load_avpp(handle, cStr)
        }
        if ok {
            onCanvasNeedsRedraw?()
            return .success(())
        }
        return .failure(captureLastError(fallbackStatus: .corruptDocument))
    }

    @discardableResult
    public func exportImage(path: String, format: ExportFormatChoice) -> Bool {
        if case .success = exportImageWithResult(path: path, format: format) {
            return true
        }
        return false
    }

    public func exportImageWithResult(path: String, format: ExportFormatChoice) -> Result<Void, EngineError> {
        guard !isPerformingBackgroundIO else {
            return .failure(.operationAlreadyInProgress())
        }
        guard let handle = activeHandle else {
            let error = EngineError.engineNotAttached(operation: StudioL10n.string("Exportar imagen"))
            lastError = error
            return .failure(error)
        }
        drainStrokeSamples()
        if format.isTimelapse {
            let error = EngineError(
                status: .invalidArgument,
                diagnosticMessage: StudioL10n.string("La exportación de time-lapse requiere la ruta asíncrona.")
            )
            lastError = error
            return .failure(error)
        }
        let ok = path.withCString { cStr in
            engine_export_image(handle, cStr, format.ffiValue)
        }
        if ok {
            return .success(())
        }
        return .failure(captureLastError(fallbackStatus: .ioError))
    }

    /// Leases exclusive handle access to `EngineFileIOActor` so blocking Rust serialization/disk I/O
    /// runs completely off `@MainActor` without ever racing with `tickAndRender` or `shutdown()`.
    private func performSerializedBackgroundIO(
        operationName: String,
        clearSamplesBeforeLease: Bool,
        work: @Sendable (EngineFileIOActor, UInt) async -> EngineFileIOOutcome
    ) async -> Result<Void, EngineError> {
        guard !isPerformingBackgroundIO else {
            let err = EngineError.operationAlreadyInProgress()
            lastError = err
            return .failure(err)
        }
        guard let box = handleBox, let raw = box.raw else {
            let err = EngineError.engineNotAttached(operation: operationName)
            lastError = err
            return .failure(err)
        }

        if clearSamplesBeforeLease {
            sampleRing.clear()
            leaseOverflowSamples.removeAll()
        } else {
            drainStrokeSamples()
        }

        isPerformingBackgroundIO = true
        onBackgroundIOChanged?(true)
        leasedHandleBox = box
        handleBox = nil
        let handleAddress = UInt(bitPattern: raw)
        let actor = fileIOActor

        let outcome = await work(actor, handleAddress)

        isPerformingBackgroundIO = false
        let returnedBox = leasedHandleBox
        leasedHandleBox = nil
        if pendingShutdownAfterIO {
            pendingShutdownAfterIO = false
            returnedBox?.destroyNow()
        } else {
            handleBox = returnedBox
            // Flush strokes buffered during the lease in order (ring first, then overflow).
            drainStrokeSamples()
            onBackgroundIOChanged?(false)
        }

        if case .failure(let error) = outcome.result {
            lastError = error
            if error.requiresEngineRecreation {
                reportHealthFailureOnce(error)
            }
        } else if outcome.isDeviceLost || outcome.isPoisoned {
            let healthError = EngineError(
                status: outcome.isPoisoned ? .poisoned : .gpuError,
                diagnosticMessage: outcome.gpuDiagnostic
                    ?? StudioL10n.string("El motor gráfico reportó un error crítico durante la operación de archivo."),
                gpuDiagnosticMessage: outcome.gpuDiagnostic,
                isPoisoned: outcome.isPoisoned,
                isDeviceLost: outcome.isDeviceLost
            )
            reportHealthFailureOnce(healthError)
        }
        return outcome.result
    }

    /// Off-main-thread instant drying: on a fully wet 4K sheet `engine_dry_instantly` takes
    /// seconds of GPU work, which must never freeze `@MainActor` (no spinning cursor).
    public func dryInstantlyAsync() async -> Result<Void, EngineError> {
        let result = await performSerializedBackgroundIO(
            operationName: StudioL10n.string("Secado instantáneo"),
            clearSamplesBeforeLease: false
        ) { actor, handleAddress in
            await actor.dryInstantly(handleAddress: handleAddress)
        }
        onCanvasNeedsRedraw?()
        return result
    }

    /// Off-main-thread merge-down (the engine dries the active layer before baking it below).
    public func mergeLayerDownAsync(at index: UInt32) async -> Result<Void, EngineError> {
        let result = await performSerializedBackgroundIO(
            operationName: StudioL10n.string("Fusionar hacia abajo"),
            clearSamplesBeforeLease: false
        ) { actor, handleAddress in
            await actor.mergeLayerDown(handleAddress: handleAddress, index: index)
        }
        onCanvasNeedsRedraw?()
        return result
    }

    /// Move, copy or erase the active layer's paint inside `outline`. Succeeds with `false` when
    /// there was nothing to change.
    public func editRegionAsync(
        outline: [CGPoint],
        transform: CGAffineTransform,
        mode: RegionEditMode,
        replacingLastEdit: Bool
    ) async -> Result<Bool, EngineError> {
        let points = outline.flatMap { [Float($0.x), Float($0.y)] }
        let matrix = [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty].map { Float($0) }
        let changed = OSAllocatedUnfairLock(initialState: false)
        let result = await performSerializedBackgroundIO(
            operationName: StudioL10n.string("Selección"),
            clearSamplesBeforeLease: false
        ) { actor, handleAddress in
            let (outcome, didChange) = await actor.editRegion(
                handleAddress: handleAddress, outline: points, transform: matrix, mode: mode,
                replacingLast: replacingLastEdit
            )
            changed.withLock { $0 = didChange }
            return outcome
        }
        onCanvasNeedsRedraw?()
        return result.map { changed.withLock { $0 } }
    }

    public func importImageLayerAsync(_ image: ImportedImage, name: String) async -> Result<Void, EngineError> {
        let result = await performSerializedBackgroundIO(
            operationName: StudioL10n.string("Importar imagen"),
            clearSamplesBeforeLease: false
        ) { actor, handleAddress in
            await actor.importImageLayer(handleAddress: handleAddress, image: image, name: name)
        }
        onCanvasNeedsRedraw?()
        return result
    }

    public func cropCanvasAsync(frame: CGRect) async -> Result<Void, EngineError> {
        guard let x = Int32(exactly: frame.minX), let y = Int32(exactly: frame.minY),
              let width = UInt32(exactly: frame.width), let height = UInt32(exactly: frame.height) else {
            return .failure(EngineError(status: .invalidArgument, diagnosticMessage: "Invalid crop frame \(frame)"))
        }
        let result = await performSerializedBackgroundIO(
            operationName: StudioL10n.string("Recortar el pliego"),
            clearSamplesBeforeLease: true
        ) { actor, handleAddress in
            await actor.cropCanvas(handleAddress: handleAddress, x: x, y: y, width: width, height: height)
        }
        onCanvasNeedsRedraw?()
        return result
    }

    /// Non-blocking off-main-thread `.avpp` save returning structured Rust diagnostics on error.
    public func saveAvppAsync(path: String) async -> Result<Void, EngineError> {
        await performSerializedBackgroundIO(
            operationName: StudioL10n.string("Guardar obra"),
            clearSamplesBeforeLease: false
        ) { actor, handleAddress in
            await actor.saveAvpp(handleAddress: handleAddress, path: path)
        }
    }

    /// Non-blocking off-main-thread `.avpp` load returning structured Rust diagnostics on error.
    public func loadAvppAsync(path: String) async -> Result<Void, EngineError> {
        let result = await performSerializedBackgroundIO(
            operationName: StudioL10n.string("Abrir obra"),
            clearSamplesBeforeLease: true
        ) { actor, handleAddress in
            await actor.loadAvpp(handleAddress: handleAddress, path: path)
        }
        if case .success = result {
            onCanvasNeedsRedraw?()
        }
        return result
    }

    /// Non-blocking off-main-thread image, OpenRaster, or time-lapse export returning structured Rust diagnostics.
    public func exportImageAsync(
        path: String,
        format: ExportFormatChoice,
        cancellationToken: ExportCancellationToken? = nil,
        onProgress: (@Sendable (ExportProgressUpdate) -> Void)? = nil
    ) async -> Result<Void, EngineError> {
        if format.isTimelapse {
            return await performSerializedBackgroundIO(
                operationName: StudioL10n.string("Exportar time-lapse"),
                clearSamplesBeforeLease: false
            ) { actor, handleAddress in
                await actor.exportTimelapse(
                    handleAddress: handleAddress,
                    path: path,
                    cancellationToken: cancellationToken,
                    onProgress: onProgress
                )
            }
        }
        let formatFFI = format.ffiValue
        return await performSerializedBackgroundIO(
            operationName: StudioL10n.string("Exportar imagen"),
            clearSamplesBeforeLease: false
        ) { actor, handleAddress in
            await actor.exportImage(handleAddress: handleAddress, path: path, formatFFI: formatFFI)
        }
    }

    /// Non-blocking off-main-thread crash-safe atomic autosave (Rust serialize + rename + dir `fsync`).
    public func writeRecoveryAtomicallyAsync(
        recoveryDirectory: URL,
        targetURL: URL,
        tempURL: URL
    ) async -> Result<Void, EngineError> {
        await performSerializedBackgroundIO(
            operationName: StudioL10n.string("Autoguardado"),
            clearSamplesBeforeLease: false
        ) { actor, handleAddress in
            await actor.writeRecoveryAtomically(
                handleAddress: handleAddress,
                recoveryDirectory: recoveryDirectory,
                targetURL: targetURL,
                tempURL: tempURL
            )
        }
    }

    // MARK: - Frame Loop & Telemetry

    @discardableResult
    public func tickAndRender(dtSec: Float) -> Bool {
        if isPerformingBackgroundIO {
            return true
        }
        guard let handle = activeHandle else { return false }
        drainStrokeSamples()
        let ok = engine_tick_and_render(handle, dtSec)
        if !ok {
            let status = Self.readLastStatus()
            if engine_is_device_lost(handle) || engine_is_poisoned(handle)
                || status == .poisoned || status == .internalPanic
            {
                _ = captureLastError(fallbackStatus: .gpuError)
            }
        } else if engine_is_device_lost(handle) || engine_is_poisoned(handle) {
            _ = inspectEngineHealth()
        }
        return ok
    }

    public func pollTelemetry() -> TelemetrySnapshot {
        if isPerformingBackgroundIO {
            return lastTelemetryCache
        }
        guard let handle = activeHandle else { return TelemetrySnapshot() }
        let snapshot = TelemetrySnapshot(cValue: engine_get_telemetry(handle))
        lastTelemetryCache = snapshot
        return snapshot
    }
}
