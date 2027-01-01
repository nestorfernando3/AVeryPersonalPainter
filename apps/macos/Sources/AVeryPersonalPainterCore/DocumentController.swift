import AppKit
import CAvppEngine
import CoreGraphics
import Foundation
import Observation

// MARK: - Canvas & Export Formats

public enum CanvasPresetChoice: Hashable, Identifiable, Sendable {
    case preset2K
    case preset4K
    case a4Portrait
    case a4Landscape
    case ratio3x2
    case a4Portrait300
    case a4Landscape300
    case custom(width: Int, height: Int)

    public static let standardCases: [CanvasPresetChoice] = [
        .preset2K,
        .preset4K,
        .a4Portrait,
        .a4Landscape,
        .ratio3x2,
        .a4Portrait300,
        .a4Landscape300,
    ]

    public static let allCases: [CanvasPresetChoice] = standardCases

    public var rawValue: UInt32 {
        switch self {
        case .preset2K: 0
        case .preset4K: 1
        case .a4Portrait: 2
        case .a4Landscape: 3
        case .ratio3x2: 4
        case .a4Portrait300: 5
        case .a4Landscape300: 6
        case .custom: 7
        }
    }

    public var id: String {
        switch self {
        case .custom(let width, let height):
            "custom-\(width)x\(height)"
        default:
            "preset-\(rawValue)"
        }
    }

    public var isCustom: Bool {
        if case .custom = self { return true }
        return false
    }

    public var customDimensions: (width: UInt32, height: UInt32)? {
        guard case .custom(let width, let height) = self,
              let w = UInt32(exactly: width),
              let h = UInt32(exactly: height),
              w > 0, h > 0 else {
            return nil
        }
        return (w, h)
    }

    public var label: String {
        switch self {
        case .preset2K: StudioL10n.string("2K Cuadrado")
        case .preset4K: StudioL10n.string("4K Cuadrado")
        case .a4Portrait: StudioL10n.string("A4 Vertical")
        case .a4Landscape: StudioL10n.string("A4 Horizontal")
        case .ratio3x2: StudioL10n.string("3:2 Paisaje")
        case .a4Portrait300: StudioL10n.string("A4 Vertical · 300 ppp")
        case .a4Landscape300: StudioL10n.string("A4 Horizontal · 300 ppp")
        case .custom: StudioL10n.string("Personalizado")
        }
    }

    public var title: String { label }

    public var shortLabel: String {
        switch self {
        case .preset2K: "2K"
        case .preset4K: "4K"
        case .a4Portrait: StudioL10n.string("A4 V")
        case .a4Landscape: StudioL10n.string("A4 H")
        case .ratio3x2: "3:2"
        case .a4Portrait300: StudioL10n.string("A4 V 300")
        case .a4Landscape300: StudioL10n.string("A4 H 300")
        case .custom(let width, let height): "\(width)×\(height)"
        }
    }

    public var detailLabel: String {
        switch self {
        case .preset2K: "2048 × 2048"
        case .preset4K: "4096 × 4096"
        case .a4Portrait: "2048 × 2880"
        case .a4Landscape: "2880 × 2048"
        case .ratio3x2: "3072 × 2048"
        case .a4Portrait300: "2496 × 3520"
        case .a4Landscape300: "3520 × 2496"
        case .custom(let width, let height): "\(width) × \(height)"
        }
    }

    public var pixelSize: CGSize {
        switch self {
        case .preset2K: CGSize(width: 2048, height: 2048)
        case .preset4K: CGSize(width: 4096, height: 4096)
        case .a4Portrait: CGSize(width: 2048, height: 2880)
        case .a4Landscape: CGSize(width: 2880, height: 2048)
        case .ratio3x2: CGSize(width: 3072, height: 2048)
        case .a4Portrait300: CGSize(width: 2496, height: 3520)
        case .a4Landscape300: CGSize(width: 3520, height: 2496)
        case .custom(let width, let height): CGSize(width: max(width, 0), height: max(height, 0))
        }
    }

    public var ffiValue: UInt32 {
        switch self {
        case .preset2K: UInt32(AvppCanvasPreset_Canvas2K.rawValue)
        case .preset4K: UInt32(AvppCanvasPreset_Canvas4K.rawValue)
        case .a4Portrait: UInt32(AvppCanvasPreset_CanvasA4Portrait.rawValue)
        case .a4Landscape: UInt32(AvppCanvasPreset_CanvasA4Landscape.rawValue)
        case .ratio3x2: UInt32(AvppCanvasPreset_Canvas3x2Landscape.rawValue)
        case .a4Portrait300: UInt32(AvppCanvasPreset_CanvasA4Portrait300.rawValue)
        case .a4Landscape300: UInt32(AvppCanvasPreset_CanvasA4Landscape300.rawValue)
        case .custom: UInt32(AvppCanvasPreset_Canvas2K.rawValue)
        }
    }

    public static func matchingDimensions(width: UInt32, height: UInt32) -> CanvasPresetChoice? {
        guard width > 0, height > 0 else { return nil }
        if let standard = standardCases.first(where: {
            UInt32($0.pixelSize.width) == width && UInt32($0.pixelSize.height) == height
        }) {
            return standard
        }
        return .custom(width: Int(width), height: Int(height))
    }
}

public enum ExportFormatChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case png8DisplayP3 = 0
    case png16DisplayP3 = 1
    case png8Srgb = 2
    case jpegDisplayP3 = 3
    case jpegSrgb = 4
    case openRasterLayers = 5
    case photoshopLayers = 6
    /// Not an engine image format: the undo history replayed headlessly and encoded to H.264.
    case timelapseMovie = 100

    public var id: UInt32 { rawValue }

    /// `true` for the time-lapse film, which is produced by `TimelapseMovieWriter`, not `engine_export_image`.
    public var isTimelapse: Bool { self == .timelapseMovie }

    public var label: String {
        switch self {
        case .png8DisplayP3: StudioL10n.string("PNG 8-bit · Display P3")
        case .png16DisplayP3: StudioL10n.string("PNG 16-bit · Display P3")
        case .png8Srgb: StudioL10n.string("PNG 8-bit · sRGB perceptual")
        case .jpegDisplayP3: StudioL10n.string("JPEG · Display P3")
        case .jpegSrgb: StudioL10n.string("JPEG · sRGB perceptual")
        case .openRasterLayers: StudioL10n.string("OpenRaster por capas")
        case .photoshopLayers: StudioL10n.string("Photoshop por capas")
        case .timelapseMovie: StudioL10n.string("Time-lapse del proceso")
        }
    }

    public var caption: String {
        switch self {
        case .png8DisplayP3: StudioL10n.string("Gama amplia con perfil ICC Display P3 embebido")
        case .png16DisplayP3: StudioL10n.string("16 bits por canal · ideal para archivo e impresión")
        case .png8Srgb: StudioL10n.string("Conversión perceptual OKLCh → sRGB fiel para web")
        case .jpegDisplayP3: StudioL10n.string("Compresión ligera con perfil ICC Display P3")
        case .jpegSrgb: StudioL10n.string("Compatibilidad universal con mapeo perceptual OKLCh")
        case .openRasterLayers: StudioL10n.string("Papel y una capa por PNG para Krita o GIMP; para seguir pintando, guarda en .avpp")
        case .photoshopLayers: StudioL10n.string("PSD de 8 bits en sRGB con el papel y cada capa en modo multiplicar o trama")
        case .timelapseMovie: StudioL10n.string("Vídeo H.264 con cada paso del historial, sin tocar la obra abierta")
        }
    }

    public var fileExtension: String {
        switch self {
        case .png8DisplayP3, .png16DisplayP3, .png8Srgb: "png"
        case .jpegDisplayP3, .jpegSrgb: "jpg"
        case .openRasterLayers: "ora"
        case .photoshopLayers: "psd"
        case .timelapseMovie: "mov"
        }
    }

    public var ffiValue: UInt32 {
        switch self {
        case .png8DisplayP3: UInt32(AvppExportFormat_Png8DisplayP3.rawValue)
        case .png16DisplayP3: UInt32(AvppExportFormat_Png16DisplayP3.rawValue)
        case .png8Srgb: UInt32(AvppExportFormat_Png8Srgb.rawValue)
        case .jpegDisplayP3: UInt32(AvppExportFormat_JpegDisplayP3.rawValue)
        case .jpegSrgb: UInt32(AvppExportFormat_JpegSrgb.rawValue)
        case .openRasterLayers: UInt32(AvppExportFormat_OpenRasterLayers.rawValue)
        case .photoshopLayers: UInt32(AvppExportFormat_PhotoshopLayers.rawValue)
        // Never sent to `engine_export_image` (routed to the time-lapse path); an invalid value
        // makes any accidental call fail with `InvalidArgument` instead of exporting something else.
        case .timelapseMovie: UInt32.max
        }
    }

    public var colorProfileLabel: String {
        switch self {
        case .png8DisplayP3, .png16DisplayP3, .jpegDisplayP3:
            "Display P3"
        case .png8Srgb, .jpegSrgb, .openRasterLayers, .photoshopLayers:
            "sRGB"
        case .timelapseMovie:
            "H.264 · Rec. 709"
        }
    }

    public func effectiveExportSize(for canvasSize: CGSize) -> CGSize {
        let cw = max(Int(canvasSize.width.rounded()), 1)
        let ch = max(Int(canvasSize.height.rounded()), 1)
        guard isTimelapse else {
            return CGSize(width: cw, height: ch)
        }
        let side = Float(min(max(TimelapseExportRunner.maxSide, 64), 4096))
        let scale = min(side / Float(max(cw, ch)), 1.0)
        let even: (Float) -> Int = { value in
            let rounded = max(Int(value.rounded()), 2)
            return rounded & ~1
        }
        return CGSize(width: even(Float(cw) * scale), height: even(Float(ch) * scale))
    }
}

// MARK: - Background File Operation Progress & Structured Alert State

public enum FileOperationKind: String, Equatable, Hashable, Sendable {
    case saving
    case opening
    case exporting
    case exportingTimelapse
    case autosaving
    case restoringRecovery
    /// Instant drying of a heavily wet active layer (seconds of GPU work on 4K sheets).
    case drying
    /// Merging the active layer down (dries it first, then bakes it into the layer below).
    case mergingLayers
    case editingSelection
    case croppingSheet
    case importingImage

    public var symbolName: String {
        switch self {
        case .saving: "square.and.arrow.down"
        case .opening: "folder"
        case .exporting: "photo.on.rectangle.angled"
        case .exportingTimelapse: "film"
        case .autosaving: "clock.arrow.circlepath"
        case .restoringRecovery: "arrow.counterclockwise.circle"
        case .drying: "sun.max"
        case .mergingLayers: "square.3.layers.3d.down.right"
        case .editingSelection: "lasso"
        case .croppingSheet: "crop"
        case .importingImage: "photo.badge.plus"
        }
    }

    public var statusTitle: String {
        switch self {
        case .saving: StudioL10n.string("Guardando obra…")
        case .opening: StudioL10n.string("Abriendo obra…")
        case .exporting: StudioL10n.string("Exportando imagen…")
        case .exportingTimelapse: StudioL10n.string("Exportando time-lapse…")
        case .autosaving: StudioL10n.string("Guardando copia de seguridad…")
        case .restoringRecovery: StudioL10n.string("Restaurando recuperación automática…")
        case .drying: StudioL10n.string("Secando la capa…")
        case .mergingLayers: StudioL10n.string("Fusionando capas…")
        case .editingSelection: StudioL10n.string("Cambiando la selección…")
        case .croppingSheet: StudioL10n.string("Cambiando el tamaño del pliego…")
        case .importingImage: StudioL10n.string("Importando imagen…")
        }
    }
}

/// Observable background I/O progress descriptor displayed in the studio chrome without blocking UI interaction.
public struct FileOperationProgress: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: FileOperationKind
    public let documentName: String
    public let startedAt: Date
    /// Normalized completion fraction in `0.0...1.0` when determinate progress is available.
    public var fractionCompleted: Double?
    /// Optional localized step detail (e.g. `"Fotograma 4 de 12"`, `"Codificando vídeo…"`, `"Cancelando…"`).
    public var statusDetail: String?
    /// `true` when the artist can cancel the operation via the banner Cancel button or `Esc`.
    public var isCancellable: Bool
    /// `true` once cancellation has been requested and the worker is winding down.
    public var isCancelling: Bool

    public init(
        id: UUID = UUID(),
        kind: FileOperationKind,
        documentName: String,
        startedAt: Date = Date(),
        fractionCompleted: Double? = nil,
        statusDetail: String? = nil,
        isCancellable: Bool = false,
        isCancelling: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.documentName = documentName
        self.startedAt = startedAt
        self.fractionCompleted = fractionCompleted
        self.statusDetail = statusDetail
        self.isCancellable = isCancellable
        self.isCancelling = isCancelling
    }

    public var localizedMessage: String {
        kind.statusTitle
    }
}

/// Identifies the operation that failed so the window-attached `NSAlert` sheet offers exact recovery actions.
public enum StudioErrorAlertContext: Equatable, Hashable, Sendable {
    case save(url: URL)
    case open(url: URL)
    case export(url: URL, format: ExportFormatChoice)
    case recovery(url: URL)
    case engineHealth
}

/// Concrete recovery buttons rendered by the window-attached `NSAlert` sheet.
public enum StudioErrorAlertAction: Equatable, Hashable, Sendable {
    case retry
    case saveAs
    case openAnother
    case recreateEngine
    case discardRecovery
    case cancel

    public var localizedButtonTitle: String {
        switch self {
        case .retry: StudioL10n.string("Reintentar")
        case .saveAs: StudioL10n.string("Guardar como…")
        case .openAnother: StudioL10n.string("Abrir otro archivo…")
        case .recreateEngine: StudioL10n.string("Recrear motor gráfico")
        case .discardRecovery: StudioL10n.string("Descartar copia dañada")
        case .cancel: StudioL10n.string("Cerrar")
        }
    }
}

/// Structured alert payload carrying the real Rust `EngineError` diagnostic and concrete recovery buttons.
public struct StudioErrorAlertState: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let context: StudioErrorAlertContext
    public let error: EngineError
    public let title: String
    public let informativeText: String
    public let actions: [StudioErrorAlertAction]

    public init(
        id: UUID = UUID(),
        context: StudioErrorAlertContext,
        error: EngineError
    ) {
        self.id = id
        self.context = context
        self.error = error

        switch context {
        case .save(let url):
            self.title = StudioL10n.string("No se pudo guardar «\(url.lastPathComponent)»")
        case .open(let url):
            self.title = StudioL10n.string("No se pudo abrir «\(url.lastPathComponent)»")
        case .export(let url, _):
            self.title = StudioL10n.string("No se pudo exportar «\(url.lastPathComponent)»")
        case .recovery:
            self.title = StudioL10n.string("No se pudo restaurar la recuperación automática")
        case .engineHealth:
            self.title = error.errorDescription
                ?? StudioL10n.string("El motor gráfico encontró un error crítico")
        }

        var detailParts: [String] = []
        let diagnostic = error.userFacingDiagnosticDetail
        if !diagnostic.isEmpty {
            detailParts.append(diagnostic)
        }
        if let suggestion = error.recoverySuggestion, !suggestion.isEmpty {
            detailParts.append(suggestion)
        }
        self.informativeText = detailParts.joined(separator: "\n\n")

        if error.isABIMismatch {
            self.actions = [.cancel]
        } else if error.requiresEngineRecreation {
            switch context {
            case .recovery:
                self.actions = [.recreateEngine, .discardRecovery, .cancel]
            default:
                self.actions = [.recreateEngine, .cancel]
            }
        } else {
            switch context {
            case .save:
                self.actions = [.saveAs, .retry, .cancel]
            case .open:
                self.actions = [.retry, .openAnother, .cancel]
            case .export:
                self.actions = [.saveAs, .retry, .cancel]
            case .recovery:
                self.actions = [.retry, .discardRecovery, .cancel]
            case .engineHealth:
                self.actions = [.recreateEngine, .cancel]
            }
        }
    }
}

// MARK: - Injectable File I/O Seam for Non-Blocking Engine Execution & Unit Tests

/// Encapsulates the synchronous and asynchronous file operations invoked by `DocumentController`
/// so production code delegates cleanly to `EngineBridge`'s serialized background actor while
/// Swift Testing suites can simulate slow operations, progress transitions, and Rust failures.
public struct DocumentFileIOHandlers {
    public var saveAsync: @MainActor (URL) async -> Result<Void, EngineError>
    public var loadAsync: @MainActor (URL) async -> Result<Void, EngineError>
    public var exportAsync: @MainActor (URL, ExportFormatChoice) async -> Result<Void, EngineError>
    public var exportWithProgressAsync: (@MainActor (
        URL,
        ExportFormatChoice,
        ExportCancellationToken,
        @escaping @Sendable (ExportProgressUpdate) -> Void
    ) async -> Result<Void, EngineError>)?
    public var autosaveAsync: @MainActor (AutosaveManager) async -> Result<Void, EngineError>
    public var saveSync: @MainActor (URL) -> Result<Void, EngineError>
    public var loadSync: @MainActor (URL) -> Result<Void, EngineError>
    public var exportSync: @MainActor (URL, ExportFormatChoice) -> Result<Void, EngineError>
    public var autosaveSync: @MainActor (AutosaveManager) -> Bool

    public init(
        saveAsync: @escaping @MainActor (URL) async -> Result<Void, EngineError>,
        loadAsync: @escaping @MainActor (URL) async -> Result<Void, EngineError>,
        exportAsync: @escaping @MainActor (URL, ExportFormatChoice) async -> Result<Void, EngineError>,
        exportWithProgressAsync: (@MainActor (
            URL,
            ExportFormatChoice,
            ExportCancellationToken,
            @escaping @Sendable (ExportProgressUpdate) -> Void
        ) async -> Result<Void, EngineError>)? = nil,
        autosaveAsync: @escaping @MainActor (AutosaveManager) async -> Result<Void, EngineError>,
        saveSync: @escaping @MainActor (URL) -> Result<Void, EngineError>,
        loadSync: @escaping @MainActor (URL) -> Result<Void, EngineError>,
        exportSync: @escaping @MainActor (URL, ExportFormatChoice) -> Result<Void, EngineError>,
        autosaveSync: @escaping @MainActor (AutosaveManager) -> Bool
    ) {
        self.saveAsync = saveAsync
        self.loadAsync = loadAsync
        self.exportAsync = exportAsync
        self.exportWithProgressAsync = exportWithProgressAsync
        self.autosaveAsync = autosaveAsync
        self.saveSync = saveSync
        self.loadSync = loadSync
        self.exportSync = exportSync
        self.autosaveSync = autosaveSync
    }

    @MainActor
    public static func live(engineBridge: EngineBridge) -> DocumentFileIOHandlers {
        DocumentFileIOHandlers(
            saveAsync: { url in
                await engineBridge.saveAvppAsync(path: url.path)
            },
            loadAsync: { url in
                await engineBridge.loadAvppAsync(path: url.path)
            },
            exportAsync: { url, format in
                await engineBridge.exportImageAsync(path: url.path, format: format)
            },
            exportWithProgressAsync: { url, format, cancellationToken, onProgress in
                await engineBridge.exportImageAsync(
                    path: url.path,
                    format: format,
                    cancellationToken: cancellationToken,
                    onProgress: onProgress
                )
            },
            autosaveAsync: { manager in
                await engineBridge.writeRecoveryAtomicallyAsync(
                    recoveryDirectory: manager.recoveryDirectory,
                    targetURL: manager.recoveryFileURL,
                    tempURL: manager.tempRecoveryFileURL
                )
            },
            saveSync: { url in
                engineBridge.saveAvppWithResult(path: url.path)
            },
            loadSync: { url in
                engineBridge.loadAvppWithResult(path: url.path)
            },
            exportSync: { url, format in
                engineBridge.exportImageWithResult(path: url.path, format: format)
            },
            autosaveSync: { manager in
                manager.writeRecoveryAtomically { path in
                    engineBridge.saveAvpp(path: path)
                }
            }
        )
    }
}

// MARK: - DocumentController

/// Dedicated `@MainActor @Observable` controller owning `.avpp` document lifecycle, dirty state,
/// recent documents, crash-safe autosave, non-blocking save/open/export progress, pending canvas
/// format confirmation, and structured Rust error alert state.
@MainActor
@Observable
public final class DocumentController {
    public static let autosaveIntervalSeconds: Int = 60
    /// Retry cadence while a due autosave is deferred by an active stroke or file operation.
    public static let autosaveDeferredRetrySeconds: Int = 3
    /// Upper bound of deferred retries (≈ one extra minute) before falling back to the next interval.
    public static let autosaveDeferredMaxRetries: Int = 20

    /// `true` when there is un-autosaved work waiting for an active stroke or file operation.
    public var isAutosaveDeferred: Bool {
        hasUnautosavedChanges
            && ((isActivelyPaintingProvider?() ?? false) || activeFileOperation != nil)
    }

    /// Monotonic counter incremented on every document mutation so periodic autosave skips
    /// redundant GPU readbacks and `.avpp` disk writes when idle with no new edits.
    @ObservationIgnored
    public private(set) var dirtyRevision: UInt64 = 0

    /// Revision captured by the most recent successful autosave, explicit save, open, or reset.
    @ObservationIgnored
    public private(set) var lastAutosavedRevision: UInt64 = 0

    /// `true` only when the document has unsaved changes that have not yet been autosaved.
    public var hasUnautosavedChanges: Bool {
        hasUnsavedChanges && dirtyRevision != lastAutosavedRevision
    }

    public let recentDocumentsStore: RecentDocumentsStore
    public let autosaveManager: AutosaveManager

    @ObservationIgnored
    private let engineBridge: EngineBridge

    @ObservationIgnored
    private let ioHandlers: DocumentFileIOHandlers

    @ObservationIgnored
    private let systemRecentDocumentRecorder: @MainActor (URL) -> Void

    @ObservationIgnored
    private var autosaveTask: Task<Void, Never>?

    @ObservationIgnored
    private var pendingOpenTask: Task<Void, Never>?

    @ObservationIgnored
    private var recentRefreshTask: Task<Void, Never>?

    @ObservationIgnored
    private var activeCancellationToken: ExportCancellationToken?

    @ObservationIgnored
    private var pendingRecoveryURL: URL? = nil

    @ObservationIgnored
    private var restoredRecoveryURL: URL? = nil

    @ObservationIgnored
    public var onWindowMetadataChanged: ((_ title: String, _ isEdited: Bool) -> Void)?

    @ObservationIgnored
    public var onDocumentLoaded: (() -> Void)?

    @ObservationIgnored
    public var onToast: ((_ message: String, _ detail: String?) -> Void)?

    @ObservationIgnored
    public var isActivelyPaintingProvider: (() -> Bool)?

    public private(set) var canvasPreset: CanvasPresetChoice = .preset2K
    public var pendingCanvasPresetChange: CanvasPresetChoice? = nil

    public var currentDocumentURL: URL? {
        didSet {
            if oldValue != currentDocumentURL {
                notifyWindowMetadataChanged()
            }
        }
    }

    public var hasUnsavedChanges: Bool = false {
        didSet {
            if hasUnsavedChanges {
                if dirtyRevision == lastAutosavedRevision {
                    dirtyRevision &+= 1
                }
            } else {
                lastAutosavedRevision = dirtyRevision
            }
            if oldValue != hasUnsavedChanges {
                notifyWindowMetadataChanged()
            }
        }
    }

    public var pendingOpenDocumentURLs: [URL] = []
    public var recentDocumentURLs: [URL] = []
    public var isRecoveryBannerVisible: Bool = false
    public var recoveryTimestamp: Date? = nil

    public var newDocPresetDraft: CanvasPresetChoice = .preset2K
    public var newDocSupportDraft: SupportKindChoice = .coldPress
    public var newDocWarmthDraft: Float = 0.35
    public var exportFormatDraft: ExportFormatChoice = .png8DisplayP3

    /// Non-nil while a non-blocking `.avpp` save, open, export, or autosave runs off `@MainActor`.
    public private(set) var activeFileOperation: FileOperationProgress? = nil {
        didSet {
            guard oldValue?.id != activeFileOperation?.id else { return }
            schedulePausedSheetVeil()
        }
    }

    /// `true` once an engine-holding operation has lasted long enough to be noticed (350 ms), so the
    /// canvas shows a paused veil without flashing on quick autosaves.
    public private(set) var isPausedSheetVeilVisible: Bool = false

    @ObservationIgnored private var pausedSheetVeilTask: Task<Void, Never>?

    public static let pausedSheetVeilDelayMilliseconds: Int = 350

    private func schedulePausedSheetVeil() {
        pausedSheetVeilTask?.cancel()
        pausedSheetVeilTask = nil
        isPausedSheetVeilVisible = false
        guard let opID = activeFileOperation?.id else { return }
        pausedSheetVeilTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(DocumentController.pausedSheetVeilDelayMilliseconds))
            guard !Task.isCancelled, let self, self.activeFileOperation?.id == opID else { return }
            self.isPausedSheetVeilVisible = true
        }
    }

    /// Structured failure alert carrying real Rust FFI diagnostics + recovery actions.
    public var pendingErrorAlert: StudioErrorAlertState? = nil

    public init(
        engineBridge: EngineBridge = EngineBridge(),
        userDefaults: UserDefaults = .standard,
        recentDocumentsStore: RecentDocumentsStore? = nil,
        autosaveManager: AutosaveManager? = nil,
        ioHandlers: DocumentFileIOHandlers? = nil,
        systemRecentDocumentRecorder: (@MainActor (URL) -> Void)? = nil
    ) {
        self.engineBridge = engineBridge
        let resolvedRecents = recentDocumentsStore ?? RecentDocumentsStore(defaults: userDefaults)
        self.recentDocumentsStore = resolvedRecents
        self.autosaveManager = autosaveManager ?? AutosaveManager()
        self.ioHandlers = ioHandlers ?? .live(engineBridge: engineBridge)
        self.systemRecentDocumentRecorder = systemRecentDocumentRecorder ?? { url in
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        }
        self.recentDocumentURLs = resolvedRecents.storedRecentURLs()
    }

    public var documentDisplayTitle: String {
        currentDocumentURL?.deletingPathExtension().lastPathComponent
            ?? StudioL10n.string("Obra sin título")
    }

    public var isFileOperationInProgress: Bool {
        activeFileOperation != nil
    }

    // MARK: - Dirty State & Window Metadata

    public func markDocumentDirty() {
        dirtyRevision &+= 1
        if !hasUnsavedChanges {
            hasUnsavedChanges = true
        }
    }

    public func notifyWindowMetadataChanged() {
        onWindowMetadataChanged?(documentDisplayTitle, hasUnsavedChanges)
    }

    public func setCanvasPresetFromEngineSync(_ preset: CanvasPresetChoice) {
        canvasPreset = preset
    }

    // MARK: - Structured Error Alert Presentation

    public func reportError(_ error: EngineError, context: StudioErrorAlertContext) {
        pendingErrorAlert = StudioErrorAlertState(context: context, error: error)
    }

    public func reportEngineHealthFailure(_ error: EngineError) {
        pendingErrorAlert = StudioErrorAlertState(context: .engineHealth, error: error)
    }

    public func dismissErrorAlert() {
        pendingErrorAlert = nil
    }

    // MARK: - Safe Canvas Preset Staging

    public func requestCanvasPresetChange(_ preset: CanvasPresetChoice) {
        guard preset != canvasPreset else {
            pendingCanvasPresetChange = nil
            return
        }
        pendingCanvasPresetChange = preset
    }

    public func cancelPendingCanvasPresetChange() {
        pendingCanvasPresetChange = nil
    }

    public func completeNewDocumentCreation(preset: CanvasPresetChoice) {
        pendingCanvasPresetChange = nil
        canvasPreset = preset
        currentDocumentURL = nil
        hasUnsavedChanges = false
        autosaveManager.clearRecovery()
        if let restoredURL = restoredRecoveryURL {
            autosaveManager.clearSnapshot(at: restoredURL)
            restoredRecoveryURL = nil
        }
        autosaveManager.bindToDocument(url: nil)
        pendingRecoveryURL = nil
        isRecoveryBannerVisible = false
        recoveryTimestamp = nil
        notifyWindowMetadataChanged()
    }

    // MARK: - Finder Cold-Launch Queue, Recents & Autosave

    public func enqueueOpenDocumentURLs(_ urls: [URL]) {
        let avppURLs = urls
            .map(\.standardizedFileURL)
            .filter { $0.isFileURL && $0.pathExtension.lowercased() == "avpp" }
        guard !avppURLs.isEmpty else { return }
        for url in avppURLs where !pendingOpenDocumentURLs.contains(url) {
            pendingOpenDocumentURLs.append(url)
        }
    }

    public func refreshRecentDocuments() {
        recentRefreshTask?.cancel()
        recentRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshRecentDocumentsAsync()
        }
    }

    public func refreshRecentDocumentsAsync() async {
        let plan = recentDocumentsStore.makeRefreshPlan()
        let keptPaths = await RecentDocumentsStore.executeRefreshPlanOffMain(plan)
        guard !Task.isCancelled else { return }
        let updated = recentDocumentsStore.commitFilteredPaths(keptPaths, comparingAgainst: plan.storedRaw)
        if updated != recentDocumentURLs {
            recentDocumentURLs = updated
        }
    }

    public func clearRecentDocuments() {
        recentRefreshTask?.cancel()
        recentRefreshTask = nil
        recentDocumentsStore.clear()
        recentDocumentURLs = []
    }

    public func handleEngineAttached() {
        startAutosaveLoop()
        refreshRecentDocuments()

        let queuedAvpp = pendingOpenDocumentURLs.filter {
            $0.isFileURL && $0.pathExtension.lowercased() == "avpp"
        }
        pendingOpenDocumentURLs.removeAll()

        // ADR-0007: single window, single open document. Open only the latest requested `.avpp`
        // asynchronously off `@MainActor` instead of blocking launch in a synchronous loop.
        if let targetURL = queuedAvpp.last {
            pendingOpenTask?.cancel()
            pendingOpenTask = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled else { return }
                _ = await self.loadDocumentAsync(from: targetURL)
            }
        } else if let candidateURL = autosaveManager.activeRecoverySnapshotURL {
            pendingRecoveryURL = candidateURL
            recoveryTimestamp = autosaveManager.recoveryTimestamp(for: candidateURL)
            isRecoveryBannerVisible = true
        }

        notifyWindowMetadataChanged()
    }

    public func startAutosaveLoop() {
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(DocumentController.autosaveIntervalSeconds))
                guard !Task.isCancelled, self != nil else { break }
                // If the artist is mid-stroke (or another file operation runs) when the interval
                // elapses, retry every few seconds instead of waiting a whole extra interval.
                var retries = 0
                while !Task.isCancelled, self?.isAutosaveDeferred == true,
                      retries < DocumentController.autosaveDeferredMaxRetries {
                    try? await Task.sleep(for: .seconds(DocumentController.autosaveDeferredRetrySeconds))
                    retries += 1
                }
                guard !Task.isCancelled, let self else { break }
                _ = await self.performPeriodicAutosaveIfNeededAsync()
            }
        }
    }

    public func stopAutosaveLoop() {
        autosaveTask?.cancel()
        autosaveTask = nil
    }

    @discardableResult
    public func performPeriodicAutosaveIfNeeded() -> Bool {
        guard hasUnautosavedChanges,
              engineBridge.isAttached,
              !(isActivelyPaintingProvider?() ?? false),
              !isRecoveryBannerVisible,
              activeFileOperation == nil else {
            return false
        }
        let capturedRevision = dirtyRevision
        let ok = ioHandlers.autosaveSync(autosaveManager)
        if ok {
            lastAutosavedRevision = capturedRevision
        }
        return ok
    }

    @discardableResult
    public func performPeriodicAutosaveIfNeededAsync() async -> Bool {
        guard hasUnautosavedChanges,
              engineBridge.isAttached,
              !(isActivelyPaintingProvider?() ?? false),
              !isRecoveryBannerVisible,
              activeFileOperation == nil else {
            return false
        }
        let capturedRevision = dirtyRevision
        let op = FileOperationProgress(kind: .autosaving, documentName: documentDisplayTitle)
        activeFileOperation = op
        defer {
            if activeFileOperation?.id == op.id {
                activeFileOperation = nil
            }
        }
        let result = await ioHandlers.autosaveAsync(autosaveManager)
        if case .success = result {
            lastAutosavedRevision = capturedRevision
            return true
        }
        return false
    }

    // MARK: - Long-Running Engine Operations

    /// Runs a long engine operation (instant drying, layer merge) off `@MainActor` under the same
    /// exclusive-operation guard and progress pill as file I/O, so it never overlaps a save/open.
    @discardableResult
    public func performExclusiveEngineOperation(
        kind: FileOperationKind,
        _ work: () async -> Result<Void, EngineError>
    ) async -> Result<Void, EngineError> {
        guard activeFileOperation == nil else {
            return .failure(.operationAlreadyInProgress())
        }
        let op = FileOperationProgress(kind: kind, documentName: documentDisplayTitle)
        activeFileOperation = op
        defer {
            if activeFileOperation?.id == op.id {
                activeFileOperation = nil
            }
        }
        return await work()
    }

    // MARK: - Save, Open, Export & Recovery (Non-Blocking Async + Sync Compat)

    @discardableResult
    public func saveDocumentAsync(to url: URL) async -> Result<Void, EngineError> {
        let standardized = url.standardizedFileURL
        guard activeFileOperation == nil else {
            let busy = EngineError.operationAlreadyInProgress()
            reportError(busy, context: .save(url: standardized))
            return .failure(busy)
        }
        let op = FileOperationProgress(kind: .saving, documentName: standardized.lastPathComponent)
        activeFileOperation = op
        defer {
            if activeFileOperation?.id == op.id {
                activeFileOperation = nil
            }
        }

        let savedRevision = dirtyRevision
        let result = await ioHandlers.saveAsync(standardized)
        await handleSaveResultAsync(result, url: standardized, savedRevision: savedRevision)
        return result
    }

    @discardableResult
    public func saveDocument(to url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let result = ioHandlers.saveSync(standardized)
        handleSaveResult(result, url: standardized)
        if case .success = result {
            return true
        }
        return false
    }

    private func handleSaveResultAsync(
        _ result: Result<Void, EngineError>,
        url standardized: URL,
        savedRevision: UInt64
    ) async {
        switch result {
        case .success:
            // Cancel any slower startup/sheet refresh so it cannot overwrite the newly recorded URL.
            recentRefreshTask?.cancel()
            recentRefreshTask = nil

            currentDocumentURL = standardized
            // Only clear `hasUnsavedChanges` if no new edits or flushed strokes arrived while
            // `saveAsync` was in flight; otherwise preserve unsaved status and advance
            // `lastAutosavedRevision` to the saved snapshot revision.
            if dirtyRevision == savedRevision {
                hasUnsavedChanges = false
            } else {
                lastAutosavedRevision = savedRevision
                if !hasUnsavedChanges {
                    hasUnsavedChanges = true
                }
            }
            pendingRecoveryURL = nil
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil

            var urlsToDelete: [URL] = [autosaveManager.recoveryFileURL]
            if let restoredURL = restoredRecoveryURL {
                urlsToDelete.append(restoredURL)
                restoredRecoveryURL = nil
            }
            autosaveManager.bindToDocument(url: standardized)
            urlsToDelete.append(autosaveManager.recoveryFileURL)
            await AutosaveManager.clearSnapshotsOffMain(urlsToDelete, inside: autosaveManager.recoveryDirectory)

            let recordPlan = recentDocumentsStore.makeRecordPlan(for: standardized)
            let keptPaths = await RecentDocumentsStore.executeRefreshPlanOffMain(recordPlan)
            recentDocumentURLs = recentDocumentsStore.commitFilteredPaths(keptPaths, comparingAgainst: recordPlan.storedRaw)
            systemRecentDocumentRecorder(standardized)
            notifyWindowMetadataChanged()
            onToast?(StudioL10n.string("Obra guardada"), standardized.lastPathComponent)
        case .failure(let error):
            reportError(error, context: .save(url: standardized))
        }
    }

    private func handleSaveResult(_ result: Result<Void, EngineError>, url standardized: URL) {
        switch result {
        case .success:
            recentRefreshTask?.cancel()
            recentRefreshTask = nil
            currentDocumentURL = standardized
            hasUnsavedChanges = false
            autosaveManager.clearRecovery()
            if let restoredURL = restoredRecoveryURL {
                autosaveManager.clearSnapshot(at: restoredURL)
                restoredRecoveryURL = nil
            }
            autosaveManager.bindToDocument(url: standardized)
            autosaveManager.clearRecovery()
            pendingRecoveryURL = nil
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            recentDocumentURLs = recentDocumentsStore.record(standardized)
            systemRecentDocumentRecorder(standardized)
            notifyWindowMetadataChanged()
            onToast?(StudioL10n.string("Obra guardada"), standardized.lastPathComponent)
        case .failure(let error):
            reportError(error, context: .save(url: standardized))
        }
    }

    @discardableResult
    public func loadDocumentAsync(from url: URL) async -> Result<Void, EngineError> {
        let standardized = url.standardizedFileURL
        guard activeFileOperation == nil else {
            let busy = EngineError.operationAlreadyInProgress()
            reportError(busy, context: .open(url: standardized))
            return .failure(busy)
        }
        let op = FileOperationProgress(kind: .opening, documentName: standardized.lastPathComponent)
        activeFileOperation = op
        defer {
            if activeFileOperation?.id == op.id {
                activeFileOperation = nil
            }
        }

        let result = await ioHandlers.loadAsync(standardized)
        await handleLoadResultAsync(result, url: standardized)
        return result
    }

    @discardableResult
    public func loadDocument(from url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let result = ioHandlers.loadSync(standardized)
        handleLoadResult(result, url: standardized)
        if case .success = result {
            return true
        }
        return false
    }

    private func handleLoadResultAsync(_ result: Result<Void, EngineError>, url standardized: URL) async {
        switch result {
        case .success:
            recentRefreshTask?.cancel()
            recentRefreshTask = nil
            var urlsToDelete: [URL] = [autosaveManager.recoveryFileURL]
            if let restoredURL = restoredRecoveryURL {
                urlsToDelete.append(restoredURL)
                restoredRecoveryURL = nil
            }
            await AutosaveManager.clearSnapshotsOffMain(urlsToDelete, inside: autosaveManager.recoveryDirectory)
            autosaveManager.bindToDocument(url: standardized)
            currentDocumentURL = standardized
            onDocumentLoaded?()
            hasUnsavedChanges = false
            pendingRecoveryURL = nil
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            let recordPlan = recentDocumentsStore.makeRecordPlan(for: standardized)
            let keptPaths = await RecentDocumentsStore.executeRefreshPlanOffMain(recordPlan)
            recentDocumentURLs = recentDocumentsStore.commitFilteredPaths(keptPaths, comparingAgainst: recordPlan.storedRaw)
            systemRecentDocumentRecorder(standardized)
            notifyWindowMetadataChanged()
            onToast?(StudioL10n.string("Obra abierta"), standardized.lastPathComponent)
        case .failure(let error):
            let exists = await Self.fileExistsOffMain(atPath: standardized.path)
            if !exists {
                recentRefreshTask?.cancel()
                recentRefreshTask = nil
                let removePlan = recentDocumentsStore.makeRemovePlan(for: standardized)
                let keptPaths = await RecentDocumentsStore.executeRefreshPlanOffMain(removePlan)
                recentDocumentURLs = recentDocumentsStore.commitFilteredPaths(keptPaths, comparingAgainst: removePlan.storedRaw)
            }
            reportError(error, context: .open(url: standardized))
        }
    }

    private nonisolated static func fileExistsOffMain(atPath path: String) async -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    private func handleLoadResult(_ result: Result<Void, EngineError>, url standardized: URL) {
        switch result {
        case .success:
            currentDocumentURL = standardized
            autosaveManager.clearRecovery()
            if let restoredURL = restoredRecoveryURL {
                autosaveManager.clearSnapshot(at: restoredURL)
                restoredRecoveryURL = nil
            }
            autosaveManager.bindToDocument(url: standardized)
            onDocumentLoaded?()
            hasUnsavedChanges = false
            pendingRecoveryURL = nil
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            recentDocumentURLs = recentDocumentsStore.record(standardized)
            systemRecentDocumentRecorder(standardized)
            notifyWindowMetadataChanged()
            onToast?(StudioL10n.string("Obra abierta"), standardized.lastPathComponent)
        case .failure(let error):
            if !FileManager.default.fileExists(atPath: standardized.path) {
                recentDocumentURLs = recentDocumentsStore.remove(standardized)
            }
            reportError(error, context: .open(url: standardized))
        }
    }

    /// Requests cooperative cancellation of the currently running cancellable file operation
    /// (such as time-lapse export). Returns `true` if a cancellable operation was active.
    @discardableResult
    public func cancelActiveFileOperation() -> Bool {
        guard var op = activeFileOperation, op.isCancellable else {
            return false
        }
        activeCancellationToken?.cancel()
        if !op.isCancelling {
            op.isCancelling = true
            op.statusDetail = StudioL10n.string("Cancelando…")
            activeFileOperation = op
        }
        return true
    }

    private func applyExportProgress(_ update: ExportProgressUpdate, operationID: UUID) {
        guard var op = activeFileOperation, op.id == operationID, !op.isCancelling else {
            return
        }
        op.fractionCompleted = update.fractionCompleted
        switch update.phase {
        case .replayingFrames:
            op.statusDetail = StudioL10n.string("Fotograma \(update.completed) de \(update.total)")
        case .encodingVideo:
            op.statusDetail = StudioL10n.string("Codificando vídeo…")
        }
        activeFileOperation = op
    }

    @discardableResult
    public func exportImageAsync(to url: URL, format: ExportFormatChoice) async -> Result<Void, EngineError> {
        let standardized = url.standardizedFileURL
        guard activeFileOperation == nil else {
            let busy = EngineError.operationAlreadyInProgress()
            reportError(busy, context: .export(url: standardized, format: format))
            return .failure(busy)
        }
        let op = FileOperationProgress(
            kind: format.isTimelapse ? .exportingTimelapse : .exporting,
            documentName: standardized.lastPathComponent,
            fractionCompleted: format.isTimelapse ? 0.0 : nil,
            isCancellable: format.isTimelapse
        )
        let cancellationToken = ExportCancellationToken()
        activeFileOperation = op
        activeCancellationToken = format.isTimelapse ? cancellationToken : nil
        defer {
            if activeFileOperation?.id == op.id {
                activeFileOperation = nil
            }
            if activeCancellationToken === cancellationToken {
                activeCancellationToken = nil
            }
        }

        let result: Result<Void, EngineError>
        if let progressExport = ioHandlers.exportWithProgressAsync {
            let opID = op.id
            result = await progressExport(standardized, format, cancellationToken) { [weak self] update in
                Task { @MainActor [weak self] in
                    self?.applyExportProgress(update, operationID: opID)
                }
            }
        } else {
            result = await ioHandlers.exportAsync(standardized, format)
        }
        handleExportResult(result, url: standardized, format: format)
        return result
    }

    @discardableResult
    public func exportImage(to url: URL, format: ExportFormatChoice) -> Bool {
        let standardized = url.standardizedFileURL
        let result = ioHandlers.exportSync(standardized, format)
        handleExportResult(result, url: standardized, format: format)
        if case .success = result {
            return true
        }
        return false
    }

    private func handleExportResult(
        _ result: Result<Void, EngineError>,
        url standardized: URL,
        format: ExportFormatChoice
    ) {
        switch result {
        case .success:
            onToast?(
                format.isTimelapse ? StudioL10n.string("Time-lapse exportado") : StudioL10n.string("Imagen exportada"),
                "\(standardized.lastPathComponent) · \(format.label)"
            )
        case .failure(let error) where error.isCancelled:
            onToast?(
                format.isTimelapse
                    ? StudioL10n.string("Time-lapse cancelado")
                    : StudioL10n.string("Exportación cancelada"),
                standardized.lastPathComponent
            )
        case .failure(let error):
            reportError(error, context: .export(url: standardized, format: format))
        }
    }

    @discardableResult
    public func restoreAutosaveRecoveryAsync() async -> Result<Void, EngineError> {
        guard let recoveryURL = pendingRecoveryURL ?? autosaveManager.activeRecoverySnapshotURL else {
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            pendingRecoveryURL = nil
            return .failure(
                EngineError(
                    status: .ioError,
                    diagnosticMessage: StudioL10n.string("No existe ningún archivo de recuperación automática disponible.")
                )
            )
        }
        guard activeFileOperation == nil else {
            let busy = EngineError.operationAlreadyInProgress()
            reportError(busy, context: .recovery(url: recoveryURL))
            return .failure(busy)
        }

        let op = FileOperationProgress(kind: .restoringRecovery, documentName: recoveryURL.lastPathComponent)
        activeFileOperation = op
        defer {
            if activeFileOperation?.id == op.id {
                activeFileOperation = nil
            }
        }

        let result = await ioHandlers.loadAsync(recoveryURL)
        handleRecoveryResult(result, recoveryURL: recoveryURL)
        return result
    }

    @discardableResult
    public func restoreAutosaveRecovery() -> Bool {
        guard let recoveryURL = pendingRecoveryURL ?? autosaveManager.activeRecoverySnapshotURL else {
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            pendingRecoveryURL = nil
            return false
        }
        let result = ioHandlers.loadSync(recoveryURL)
        handleRecoveryResult(result, recoveryURL: recoveryURL)
        if case .success = result {
            return true
        }
        return false
    }

    private func handleRecoveryResult(_ result: Result<Void, EngineError>, recoveryURL: URL) {
        switch result {
        case .success:
            if case .recovery = pendingErrorAlert?.context {
                pendingErrorAlert = nil
            }
            currentDocumentURL = nil
            autosaveManager.bindToDocument(url: nil)
            restoredRecoveryURL = recoveryURL
            pendingRecoveryURL = nil
            onDocumentLoaded?()
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            hasUnsavedChanges = true
            notifyWindowMetadataChanged()
            onToast?(
                StudioL10n.string("Recuperación automática restaurada"),
                StudioL10n.string("Guarda tu obra con ⌘S")
            )
        case .failure(let error):
            // Never delete a crash-recovery snapshot on a restore failure: transient GPU,
            // engine-poison, or I/O errors must leave the `.avpp` intact on disk so the artist
            // can retry or recreate the graphics engine, and only delete on explicit discard
            // or once the restored artwork is safely saved/closed.
            if FileManager.default.fileExists(atPath: recoveryURL.path) {
                pendingRecoveryURL = recoveryURL
                recoveryTimestamp = autosaveManager.recoveryTimestamp(for: recoveryURL) ?? recoveryTimestamp
                isRecoveryBannerVisible = true
            } else {
                pendingRecoveryURL = nil
                recoveryTimestamp = nil
                isRecoveryBannerVisible = false
            }
            reportError(error, context: .recovery(url: recoveryURL))
        }
    }

    public func discardAutosaveRecovery() {
        if let recoveryURL = pendingRecoveryURL ?? autosaveManager.activeRecoverySnapshotURL {
            autosaveManager.clearSnapshot(at: recoveryURL)
        } else {
            autosaveManager.clearRecovery()
        }
        pendingRecoveryURL = nil
        isRecoveryBannerVisible = false
        recoveryTimestamp = nil
        onToast?(StudioL10n.string("Recuperación automática descartada"), nil)
    }

    public func prepareForCleanTermination() {
        stopAutosaveLoop()
        pendingOpenTask?.cancel()
        pendingOpenTask = nil
        recentRefreshTask?.cancel()
        recentRefreshTask = nil
        activeCancellationToken?.cancel()
        activeCancellationToken = nil
        autosaveManager.clearRecovery()
        if let restoredURL = restoredRecoveryURL {
            autosaveManager.clearSnapshot(at: restoredURL)
            restoredRecoveryURL = nil
        }
        pendingRecoveryURL = nil
        isRecoveryBannerVisible = false
        recoveryTimestamp = nil
    }
}
