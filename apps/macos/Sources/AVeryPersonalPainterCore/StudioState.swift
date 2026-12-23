import AppKit
import CAvppEngine
import CoreGraphics
import Foundation
import Observation
import SwiftUI

/// Root `@MainActor @Observable` coordinator for the painting studio.
/// Composes four focused domain stores (`documentController`, `brushSettings`,
/// `referenceImageModel`, and `chrome`) alongside `engineBridge`, palette/pigment state,
/// layers, support physics, viewport camera, and live telemetry.
@MainActor
@Observable
public final class StudioModel {
    public static let minBrushSize: Float = BrushSettingsStore.minBrushSize
    public static let maxBrushSize: Float = BrushSettingsStore.maxBrushSize
    public static let autosaveIntervalSeconds: Int = DocumentController.autosaveIntervalSeconds
    public static let maxFavoriteTools: Int = BrushSettingsStore.maxFavoriteTools
    public static let savedMixtureSlotCount: Int = 8
    public static let maxRecentPaletteColors: Int = 3
    public static let brushPreviewWidth: Int = 420
    public static let brushPreviewHeight: Int = 96

    static let toolMemoriesDefaultsKey = BrushSettingsStore.toolMemoriesDefaultsKey
    private static let savedMixturesDefaultsKey = "avpp.savedMixtures"
    private static let limitedHarmonyDefaultsKey = "avpp.limitedHarmony"
    private static let kidneyBankDefaultsKey = "avpp.kidneyPaletteBank"
    private static let kidneyGradientModeDefaultsKey = "avpp.kidneyGradientMode"

    // MARK: - Composed Sub-Models & Core Services

    public let engineBridge: EngineBridge
    public let documentController: DocumentController
    public let brushSettings: BrushSettingsStore
    public let referenceImageModel: ReferenceImageModel
    public let chrome: ChromeState
    public let drawingAids = DrawingAids()
    public let regionSelection = RegionSelection()
    public let factoryPigments: [PigmentMetadata]

    public var recentDocumentsStore: RecentDocumentsStore { documentController.recentDocumentsStore }
    public var autosaveManager: AutosaveManager { documentController.autosaveManager }

    @ObservationIgnored
    private let userDefaults: UserDefaults

    @ObservationIgnored
    private var nextTrayWellIndex: Int = 0

    @ObservationIgnored
    private var brushPreviewGeneration: UInt64 = 1

    @ObservationIgnored
    private var brushPreviewRenderedGeneration: [ToolChoice: UInt64] = [:]

    @ObservationIgnored
    private var brushPreviewTask: Task<Void, Never>?

    @ObservationIgnored
    private var deferredBrushPreviewBatch: (tools: [ToolChoice], generation: UInt64)?

    /// Monotonic mixing-tray dirty/rendered generations so unchanged state or a folded palette
    /// skips redundant 1.8 MB GPU readbacks and `CGImage` allocations.
    @ObservationIgnored
    public private(set) var mixingTrayDirtyGeneration: UInt64 = 1

    @ObservationIgnored
    public private(set) var mixingTrayRenderedGeneration: UInt64 = 0

    /// Always-fresh snapshot updated on every poll without invalidating SwiftUI observers when
    /// only high-frequency metrics changed while the Telemetry HUD is hidden.
    @ObservationIgnored
    public private(set) var latestTelemetry: TelemetrySnapshot = TelemetrySnapshot()

    // MARK: - Palette, Pigments, Support, Layers, Camera & Telemetry State

    public var customPigments: [Int: PigmentMetadata] = [:]
    public var selectedPigmentSet: PigmentSetChoice = .classic14
    public var selectedKidneyBank: KidneyPaletteBank {
        didSet {
            if oldValue != selectedKidneyBank {
                userDefaults.set(selectedKidneyBank.rawValue, forKey: Self.kidneyBankDefaultsKey)
            }
        }
    }
    public var selectedKidneyGradientMode: KidneyGradientMode {
        didSet {
            if oldValue != selectedKidneyGradientMode {
                userDefaults.set(selectedKidneyGradientMode.rawValue, forKey: Self.kidneyGradientModeDefaultsKey)
            }
        }
    }
    public private(set) var recentPaletteColors: [RecentPaletteColor] = []
    public var activeRecipe: PigmentRecipeModel = .single(slot: 0, water: 0.65, load: 0.72)
    public var activeRecipeSwatchColor: Color = Color(.displayP3, red: 0.14, green: 0.24, blue: 0.65, opacity: 1.0)
    public var hasCustomSampledSwatch: Bool = false
    public var savedMixtures: [SavedMixtureSlot?] = Array(repeating: nil, count: StudioModel.savedMixtureSlotCount)
    public var mixingTrayMode: MixingTrayModeChoice = .mixBrush
    public var mixingTrayImage: CGImage?
    public var mixingTrayRevision: Int = 0

    /// Lazily cached GPU-rendered real-media brushstroke preview strips (`engine_render_brush_preview_rgba8`).
    public var brushPreviews: [ToolChoice: CGImage] = [:]

    /// Live viewport bounds size in points, synced by `CanvasNSView` for exact 100 % zoom math.
    public var viewportViewSize: CGSize = CGSize(width: 1440, height: 900)

    public var supportKind: SupportKindChoice = .coldPress
    public var supportWarmth: Float = 0.35

    public var paperHumidity: Float = 0.35 {
        didSet {
            let clamped: Float = paperHumidity.isFinite
                ? min(max(paperHumidity, 0.0), 1.0)
                : (oldValue.isFinite ? min(max(oldValue, 0.0), 1.0) : 0.35)
            if clamped != paperHumidity {
                paperHumidity = clamped
            }
        }
    }

    public var renderMoistureMap: Bool = false {
        didSet { engineBridge.setRenderMode(moistureMap: renderMoistureMap) }
    }

    public var dryingPaused: Bool = false {
        didSet { engineBridge.setDryingPaused(dryingPaused) }
    }

    public var dryingSpeed: Float = 1.0 {
        didSet {
            let clamped = min(max(dryingSpeed, 0.4), 2.5)
            if clamped != dryingSpeed {
                dryingSpeed = clamped
                return
            }
            engineBridge.setDryingSpeed(clamped)
        }
    }

    public var gravityX: Float = 0.0
    public var gravityY: Float = 0.0

    public var isLimitedHarmonyEnabled: Bool {
        didSet {
            if oldValue != isLimitedHarmonyEnabled {
                userDefaults.set(isLimitedHarmonyEnabled, forKey: Self.limitedHarmonyDefaultsKey)
            }
        }
    }

    public var renamingSavedMixtureIndex: Int? = nil
    public var savedMixtureRenameDraft: String = ""
    public var customPigmentNameDraft: String = ""
    public var customPigmentColorDraft: Color = Color(.displayP3, red: 0.24, green: 0.56, blue: 0.52, opacity: 1.0)
    public var customPigmentOpacityDraft: CustomOpacityChoice = .transparent
    public var customPigmentSlotDraft: Int = 14
    public var renamingLayerID: UInt64? = nil
    public var layerRenameDraft: String = ""

    public var layers: [LayerItem] = []
    public var activeLayerIndex: Int = 0
    public var camera: ViewportCamera = ViewportCamera()
    public var telemetry: TelemetrySnapshot = TelemetrySnapshot()

    /// Cached canvas pixel dimensions decoupled from 12–30 Hz `telemetry` updates so SwiftUI
    /// views reading `activeCanvasSize` are not invalidated during strokes.
    public private(set) var cachedCanvasSize: CGSize = .zero

    /// Discrete engine status properties decoupled from 12–30 Hz `fps`/`gpuFrameMs` telemetry polling.
    public var canUndo: Bool = false
    public var canRedo: Bool = false
    public var wetStatus: WetStatus = .dry
    public var telemetryLayerCount: UInt32 = 1
    public var telemetryActiveRecipeR: Float = 0.14
    public var telemetryActiveRecipeG: Float = 0.24
    public var telemetryActiveRecipeB: Float = 0.65

    // MARK: - App & Canvas Integration Hooks

    @ObservationIgnored
    public var onBrushVisualChanged: (() -> Void)?

    @ObservationIgnored
    public var onThemeChanged: ((StudioThemeChoice) -> Void)?

    @ObservationIgnored
    public var onWindowMetadataChanged: ((_ title: String, _ isEdited: Bool) -> Void)? {
        didSet { documentController.onWindowMetadataChanged = onWindowMetadataChanged }
    }

    @ObservationIgnored
    public var onOpenAboutWindow: (() -> Void)?

    @ObservationIgnored
    public var onRequestCanvasSample: (() -> Void)?

    /// Optional hook registered by `CanvasNSView` to recreate the Metal engine on the live `CAMetalLayer`.
    @ObservationIgnored
    public var onRecreateEngineRequested: (() -> Result<Void, EngineError>)?

    // MARK: - Initialization

    public init(
        userDefaults: UserDefaults = .standard,
        recentDocumentsStore: RecentDocumentsStore? = nil,
        autosaveManager: AutosaveManager? = nil,
        toolMemoryDebounceInterval: Duration = .milliseconds(275),
        systemRecentDocumentRecorder: (@MainActor (URL) -> Void)? = nil,
        engineBridge: EngineBridge = EngineBridge()
    ) {
        self.userDefaults = userDefaults
        self.engineBridge = engineBridge

        let docs = DocumentController(
            engineBridge: engineBridge,
            userDefaults: userDefaults,
            recentDocumentsStore: recentDocumentsStore,
            autosaveManager: autosaveManager,
            systemRecentDocumentRecorder: systemRecentDocumentRecorder
        )
        let brushes = BrushSettingsStore(
            engineBridge: engineBridge,
            userDefaults: userDefaults,
            toolMemoryDebounceInterval: toolMemoryDebounceInterval
        )
        let reference = ReferenceImageModel(userDefaults: userDefaults)
        let chromeState = ChromeState(userDefaults: userDefaults)

        self.documentController = docs
        self.brushSettings = brushes
        self.referenceImageModel = reference
        self.chrome = chromeState

        let catalog = PigmentMetadata.loadFactoryCatalog()
        self.factoryPigments = catalog
        self.isLimitedHarmonyEnabled = userDefaults.bool(forKey: Self.limitedHarmonyDefaultsKey)
        self.selectedKidneyBank = userDefaults.string(forKey: Self.kidneyBankDefaultsKey)
            .flatMap(KidneyPaletteBank.init(rawValue:)) ?? .essential
        self.selectedKidneyGradientMode = userDefaults.string(forKey: Self.kidneyGradientModeDefaultsKey)
            .flatMap(KidneyGradientMode.init(rawValue:)) ?? .spectrum
        self.savedMixtures = Self.loadSavedMixtures(from: userDefaults)

        self.activeRecipe.water = brushes.brushWater
        self.activeRecipe.load = brushes.brushLoad
        if let pb29 = catalog.first {
            self.activeRecipeSwatchColor = pb29.swatchColor
        }
        self.recentPaletteColors = Self.starterRecentPaletteColors(catalog: catalog)

        wireSubModels()
    }

    private func wireSubModels() {
        drawingAids.onSymmetryChanged = { [weak self] symmetry in
            self?.engineBridge.setSymmetry(symmetry)
        }
        engineBridge.onEngineHealthFailure = { [weak self] error in
            self?.documentController.reportEngineHealthFailure(error)
        }

        brushSettings.onBrushVisualChanged = { [weak self] in
            self?.onBrushVisualChanged?()
        }
        brushSettings.onWaterChanged = { [weak self] water in
            guard let self, abs(self.activeRecipe.water - water) > 1e-5 else { return }
            self.activeRecipe.water = water
            self.refreshActiveSwatchFromEngineIfAttached()
        }
        brushSettings.onLoadChanged = { [weak self] load in
            guard let self, abs(self.activeRecipe.load - load) > 1e-5 else { return }
            self.activeRecipe.load = load
            self.refreshActiveSwatchFromEngineIfAttached()
        }
        brushSettings.onToolSelected = { [weak self] tool in
            guard let self else { return }
            self.chrome.selectedGalleryCategory = tool.category
            if self.isBrushGalleryOpen {
                self.ensureBrushPreviewsLoaded(for: [tool])
            }
        }
        brushSettings.onToast = { [weak self] message, detail in
            self?.showToast(message: message, detail: detail)
        }

        chrome.onThemeChanged = { [weak self] theme in
            guard let self else { return }
            self.engineBridge.setStudioTheme(theme)
            self.onThemeChanged?(theme)
        }
        chrome.onCursorStyleChanged = { [weak self] in
            self?.onBrushVisualChanged?()
        }
        chrome.onShowTelemetryHUDEnabled = { [weak self] in
            // Poll fresh metrics once immediately when the HUD opens without forcing a 120 Hz
            // displayLink wakeup on a dry idle canvas.
            self?.refreshTelemetrySoon()
        }
        chrome.onBrushDynamicsPopoverClosed = { [weak self] in
            guard let self else { return }
            if self.brushSettings.liveStylusPressure != 0.0 {
                self.brushSettings.liveStylusPressure = 0.0
            }
        }
        chrome.onStrokeEnded = { [weak self] in
            self?.resumeDeferredBrushPreviewsIfNeeded()
        }
        chrome.onBrushGalleryClosed = { [weak self] in
            self?.cancelPendingBrushPreviewWork()
        }

        referenceImageModel.onToast = { [weak self] message, detail in
            self?.showToast(message: message, detail: detail)
        }

        documentController.isActivelyPaintingProvider = { [weak self] in
            self?.chrome.isActivelyPainting ?? false
        }
        documentController.onDocumentLoaded = { [weak self] in
            self?.syncDocumentStateAfterLoad()
        }
        documentController.onToast = { [weak self] message, detail in
            self?.showToast(message: message, detail: detail)
        }
    }

    // MARK: - Sub-Model Forwarding (BrushSettingsStore)

    public var selectedTool: ToolChoice {
        get { brushSettings.selectedTool }
        set { brushSettings.selectedTool = newValue }
    }
    public var lastWatercolorPaintTool: ToolChoice {
        get { brushSettings.lastWatercolorPaintTool }
        set { brushSettings.lastWatercolorPaintTool = newValue }
    }
    public var recentTools: [ToolChoice] {
        get { brushSettings.recentTools }
        set { brushSettings.recentTools = newValue }
    }
    public var favoriteTools: [ToolChoice] {
        get { brushSettings.favoriteTools }
        set { brushSettings.favoriteTools = newValue }
    }
    public var stylusEraserActive: Bool {
        get { brushSettings.stylusEraserActive }
        set { brushSettings.stylusEraserActive = newValue }
    }
    public var brushDynamics: BrushDynamicsModel {
        get { brushSettings.brushDynamics }
        set { brushSettings.brushDynamics = newValue }
    }
    public var brushSize: Float {
        get { brushSettings.brushSize }
        set { brushSettings.brushSize = newValue }
    }
    public var brushWater: Float {
        get { brushSettings.brushWater }
        set { brushSettings.brushWater = newValue }
    }
    public var brushLoad: Float {
        get { brushSettings.brushLoad }
        set { brushSettings.brushLoad = newValue }
    }
    public var stabilization: StabilizationChoice {
        get { brushSettings.stabilization }
        set { brushSettings.stabilization = newValue }
    }
    public var pressurePreset: PressurePresetChoice {
        get { brushSettings.pressurePreset }
        set { brushSettings.pressurePreset = newValue }
    }
    public var pressureSpline: PressureSplineState {
        get { brushSettings.pressureSpline }
        set { brushSettings.pressureSpline = newValue }
    }
    public var liveStylusPressure: Float {
        get { brushSettings.liveStylusPressure }
        set { brushSettings.liveStylusPressure = newValue }
    }
    public var dryBrushFrictionEnabled: Bool {
        get { brushSettings.dryBrushFrictionEnabled }
        set { brushSettings.dryBrushFrictionEnabled = newValue }
    }
    public var activeBrushSizeTier: Int { brushSettings.activeBrushSizeTier }
    public var currentMedium: MediumFamily { brushSettings.currentMedium }
    public var radialRecentTools: [ToolChoice] { brushSettings.radialRecentTools }

    public func flushPendingToolMemoryPersistence() { brushSettings.flushPendingToolMemoryPersistence() }
    public func isFavoriteTool(_ tool: ToolChoice) -> Bool { brushSettings.isFavoriteTool(tool) }
    public func favoriteSlotNumber(for tool: ToolChoice) -> Int? { brushSettings.favoriteSlotNumber(for: tool) }
    public func toggleFavoriteTool(_ tool: ToolChoice) { brushSettings.toggleFavoriteTool(tool) }
    public func resetFavoriteTools() { brushSettings.resetFavoriteTools() }
    public func resetBrushDynamics() { brushSettings.resetBrushDynamics() }
    public func selectTool(_ tool: ToolChoice) { brushSettings.selectTool(tool) }
    public func toggleRoundAndWaterBrush() { brushSettings.toggleRoundAndWaterBrush() }
    public func adjustBrushSize(byMultiplier multiplier: Float) { brushSettings.adjustBrushSize(byMultiplier: multiplier) }
    public func selectBrushSizeTier(_ tier: Int) { brushSettings.selectBrushSizeTier(tier) }
    public func isToolModifiedFromDefault(_ tool: ToolChoice) -> Bool { brushSettings.isToolModifiedFromDefault(tool) }
    public func resetActiveToolToDefaults() { brushSettings.resetActiveToolToDefaults() }
    public func applyPressurePreset(_ preset: PressurePresetChoice) { brushSettings.applyPressurePreset(preset) }
    public func updatePressureSpline(_ spline: PressureSplineState) { brushSettings.updatePressureSpline(spline) }

    // MARK: - Sub-Model Forwarding (ChromeState)

    public var studioTheme: StudioThemeChoice {
        get { chrome.studioTheme }
        set { chrome.studioTheme = newValue }
    }
    public var handedness: HandednessChoice {
        get { chrome.handedness }
        set { chrome.handedness = newValue }
    }
    public var cursorStyle: CursorStyleChoice {
        get { chrome.cursorStyle }
        set { chrome.cursorStyle = newValue }
    }
    public var isWelcomeVisible: Bool { chrome.isWelcomeVisible }
    public func dismissWelcome() { chrome.dismissWelcome() }
    public func showWelcome() { chrome.showWelcome() }

    public var showTelemetryHUD: Bool {
        get { chrome.showTelemetryHUD }
        set { chrome.showTelemetryHUD = newValue }
    }
    public var isGravityExpanded: Bool {
        get { chrome.isGravityExpanded }
        set { chrome.isGravityExpanded = newValue }
    }
    public var isFocusMode: Bool {
        get { chrome.isFocusMode }
        set { chrome.isFocusMode = newValue }
    }
    public var isActivelyPainting: Bool {
        get { chrome.isActivelyPainting }
        set { chrome.isActivelyPainting = newValue }
    }
    public var isChromeDimmedForStroke: Bool { chrome.isChromeDimmedForStroke }
    public var isPaletteOpen: Bool {
        get { chrome.isPaletteOpen }
        set { chrome.isPaletteOpen = newValue }
    }
    public var isPaletteUnfolded: Bool { chrome.isPaletteUnfolded }
    public var isPalettePinned: Bool {
        get { chrome.isPalettePinned }
        set { chrome.isPalettePinned = newValue }
    }
    public var isToolDrawerExpanded: Bool {
        get { chrome.isToolDrawerExpanded }
        set { chrome.isToolDrawerExpanded = newValue }
    }
    public var isBrushGalleryOpen: Bool {
        get { chrome.isBrushGalleryOpen }
        set { chrome.isBrushGalleryOpen = newValue }
    }
    public var isShortcutsGuideOpen: Bool {
        get { chrome.isShortcutsGuideOpen }
        set { chrome.isShortcutsGuideOpen = newValue }
    }
    public var selectedGalleryCategory: ToolCategoryChoice {
        get { chrome.selectedGalleryCategory }
        set { chrome.selectedGalleryCategory = newValue }
    }
    public var isLayersPopoverOpen: Bool {
        get { chrome.isLayersPopoverOpen }
        set { chrome.isLayersPopoverOpen = newValue }
    }
    public var isSupportPopoverOpen: Bool {
        get { chrome.isSupportPopoverOpen }
        set { chrome.isSupportPopoverOpen = newValue }
    }
    public var isPreferencesPopoverOpen: Bool {
        get { chrome.isPreferencesPopoverOpen }
        set { chrome.isPreferencesPopoverOpen = newValue }
    }
    public var isBrushDynamicsPopoverOpen: Bool {
        get { chrome.isBrushDynamicsPopoverOpen }
        set { chrome.isBrushDynamicsPopoverOpen = newValue }
    }
    public var isNewDocumentSheetOpen: Bool {
        get { chrome.isNewDocumentSheetOpen }
        set { chrome.isNewDocumentSheetOpen = newValue }
    }
    public var isExportImageSheetOpen: Bool {
        get { chrome.isExportImageSheetOpen }
        set { chrome.isExportImageSheetOpen = newValue }
    }
    public var isCustomPigmentPopoverOpen: Bool {
        get { chrome.isCustomPigmentPopoverOpen }
        set { chrome.isCustomPigmentPopoverOpen = newValue }
    }
    public var aboutShowsLicense: Bool {
        get { chrome.aboutShowsLicense }
        set { chrome.aboutShowsLicense = newValue }
    }
    public var isEditingTextField: Bool {
        get { chrome.isEditingTextField }
        set { chrome.isEditingTextField = newValue }
    }
    public var radialMenu: RadialMenuState {
        get { chrome.radialMenu }
        set { chrome.radialMenu = newValue }
    }
    public var optionDragHUD: OptionDragHUDState? {
        get { chrome.optionDragHUD }
        set { chrome.optionDragHUD = newValue }
    }
    public var toast: StudioToast? {
        get { chrome.toast }
        set { chrome.toast = newValue }
    }
    public var hasOpenTransientPopover: Bool { chrome.hasOpenTransientPopover }

    public func openRadialMenu(at point: CGPoint, in containerSize: CGSize, isDragActive: Bool = false) {
        chrome.openRadialMenu(at: point, in: containerSize, isDragActive: isDragActive)
    }
    public func closeRadialMenu() { chrome.closeRadialMenu() }
    public func dismissTransientPopoversForStroke() { chrome.dismissTransientPopoversForStroke() }
    public func closeBrushDynamicsPopover() { chrome.closeBrushDynamicsPopover() }
    public func openPreferences() { chrome.openPreferences() }
    public func toggleFocusMode() { chrome.toggleFocusMode() }
    public func handleCanvasTouchDown() { chrome.handleCanvasTouchDown() }

    public func toggleBrushGallery() {
        chrome.toggleBrushGallery(selectedToolCategory: selectedTool.category) { [weak self] category in
            self?.ensureBrushPreviewsLoaded(for: category.tools)
        }
    }

    public func togglePalette() {
        chrome.togglePalette { [weak self] in
            self?.refreshMixingTrayImage()
        }
    }

    @discardableResult
    public func dismissActiveOverlayOnEscape() -> Bool {
        chrome.dismissActiveOverlayOnEscape()
    }

    public func showToast(message: String, detail: String?, swatch: (Float, Float, Float)? = nil) {
        chrome.showToast(message: message, detail: detail, swatch: swatch)
    }

    // MARK: - Sub-Model Forwarding (DocumentController)

    public var canvasPreset: CanvasPresetChoice { documentController.canvasPreset }
    public var pendingCanvasPresetChange: CanvasPresetChoice? {
        get { documentController.pendingCanvasPresetChange }
        set { documentController.pendingCanvasPresetChange = newValue }
    }
    public var currentDocumentURL: URL? {
        get { documentController.currentDocumentURL }
        set { documentController.currentDocumentURL = newValue }
    }
    public var hasUnsavedChanges: Bool {
        get { documentController.hasUnsavedChanges }
        set { documentController.hasUnsavedChanges = newValue }
    }
    public var pendingOpenDocumentURLs: [URL] {
        get { documentController.pendingOpenDocumentURLs }
        set { documentController.pendingOpenDocumentURLs = newValue }
    }
    public var recentDocumentURLs: [URL] {
        get { documentController.recentDocumentURLs }
        set { documentController.recentDocumentURLs = newValue }
    }
    public var isRecoveryBannerVisible: Bool {
        get { documentController.isRecoveryBannerVisible }
        set { documentController.isRecoveryBannerVisible = newValue }
    }
    public var recoveryTimestamp: Date? {
        get { documentController.recoveryTimestamp }
        set { documentController.recoveryTimestamp = newValue }
    }
    public var newDocPresetDraft: CanvasPresetChoice {
        get { documentController.newDocPresetDraft }
        set { documentController.newDocPresetDraft = newValue }
    }
    public var newDocSupportDraft: SupportKindChoice {
        get { documentController.newDocSupportDraft }
        set { documentController.newDocSupportDraft = newValue }
    }
    public var newDocWarmthDraft: Float {
        get { documentController.newDocWarmthDraft }
        set { documentController.newDocWarmthDraft = newValue }
    }
    public var exportFormatDraft: ExportFormatChoice {
        get { documentController.exportFormatDraft }
        set { documentController.exportFormatDraft = newValue }
    }
    public var activeFileOperation: FileOperationProgress? { documentController.activeFileOperation }
    public var isFileOperationInProgress: Bool { documentController.isFileOperationInProgress }
    public var isPausedSheetVeilVisible: Bool { documentController.isPausedSheetVeilVisible }
    public var pendingErrorAlert: StudioErrorAlertState? {
        get { documentController.pendingErrorAlert }
        set { documentController.pendingErrorAlert = newValue }
    }
    public var documentDisplayTitle: String { documentController.documentDisplayTitle }

    public func markDocumentDirty() { documentController.markDocumentDirty() }
    public func notifyWindowMetadataChanged() { documentController.notifyWindowMetadataChanged() }
    public func enqueueOpenDocumentURLs(_ urls: [URL]) { documentController.enqueueOpenDocumentURLs(urls) }
    public func refreshRecentDocuments() { documentController.refreshRecentDocuments() }
    public func clearRecentDocuments() { documentController.clearRecentDocuments() }
    public func requestCanvasPresetChange(_ preset: CanvasPresetChoice) { documentController.requestCanvasPresetChange(preset) }
    public func cancelPendingCanvasPresetChange() { documentController.cancelPendingCanvasPresetChange() }
    public func dismissErrorAlert() { documentController.dismissErrorAlert() }

    @discardableResult
    public func performPeriodicAutosaveIfNeeded() -> Bool { documentController.performPeriodicAutosaveIfNeeded() }

    @discardableResult
    public func performPeriodicAutosaveIfNeededAsync() async -> Bool {
        await documentController.performPeriodicAutosaveIfNeededAsync()
    }

    @discardableResult
    public func restoreAutosaveRecovery() -> Bool { documentController.restoreAutosaveRecovery() }

    @discardableResult
    public func restoreAutosaveRecoveryAsync() async -> Result<Void, EngineError> {
        await documentController.restoreAutosaveRecoveryAsync()
    }

    public func discardAutosaveRecovery() { documentController.discardAutosaveRecovery() }

    @discardableResult
    public func saveDocument(to url: URL) -> Bool { documentController.saveDocument(to: url) }

    @discardableResult
    public func saveDocumentAsync(to url: URL) async -> Result<Void, EngineError> {
        await documentController.saveDocumentAsync(to: url)
    }

    @discardableResult
    public func loadDocument(from url: URL) -> Bool { documentController.loadDocument(from: url) }

    @discardableResult
    public func loadDocumentAsync(from url: URL) async -> Result<Void, EngineError> {
        await documentController.loadDocumentAsync(from: url)
    }

    @discardableResult
    public func exportImage(to url: URL, format: ExportFormatChoice) -> Bool {
        documentController.exportImage(to: url, format: format)
    }

    @discardableResult
    public func exportImageAsync(to url: URL, format: ExportFormatChoice) async -> Result<Void, EngineError> {
        await documentController.exportImageAsync(to: url, format: format)
    }

    // MARK: - Sub-Model Forwarding (ReferenceImageModel)

    public var isReferenceWindowOpen: Bool {
        get { referenceImageModel.isReferenceWindowOpen }
        set { referenceImageModel.isReferenceWindowOpen = newValue }
    }
    public var referenceImage: NSImage? {
        get { referenceImageModel.referenceImage }
        set { referenceImageModel.referenceImage = newValue }
    }
    public var referenceImageURL: URL? {
        get { referenceImageModel.referenceImageURL }
        set { referenceImageModel.referenceImageURL = newValue }
    }
    public var referenceOpacity: Double {
        get { referenceImageModel.referenceOpacity }
        set { referenceImageModel.referenceOpacity = newValue }
    }
    public var referenceGrayscale: Bool {
        get { referenceImageModel.referenceGrayscale }
        set { referenceImageModel.referenceGrayscale = newValue }
    }
    public var referenceToneMode: ReferenceToneMode {
        get { referenceImageModel.referenceToneMode }
        set { referenceImageModel.referenceToneMode = newValue }
    }
    public var referenceFlipHorizontal: Bool {
        get { referenceImageModel.referenceFlipHorizontal }
        set { referenceImageModel.referenceFlipHorizontal = newValue }
    }
    public var referenceZoom: Double {
        get { referenceImageModel.referenceZoom }
        set { referenceImageModel.referenceZoom = newValue }
    }
    public var referencePanOffset: CGSize {
        get { referenceImageModel.referencePanOffset }
        set { referenceImageModel.referencePanOffset = newValue }
    }
    public var referenceAlwaysOnTop: Bool {
        get { referenceImageModel.referenceAlwaysOnTop }
        set { referenceImageModel.referenceAlwaysOnTop = newValue }
    }
    public var isReferenceEyedropperActive: Bool {
        get { referenceImageModel.isReferenceEyedropperActive }
        set { referenceImageModel.isReferenceEyedropperActive = newValue }
    }
    public var lastReferenceSampledColor: Color? {
        get { referenceImageModel.lastReferenceSampledColor }
        set { referenceImageModel.lastReferenceSampledColor = newValue }
    }
    public var lastReferenceAchievedColor: Color? {
        get { referenceImageModel.lastReferenceAchievedColor }
        set { referenceImageModel.lastReferenceAchievedColor = newValue }
    }
    public var lastReferenceDeltaE: Double? {
        get { referenceImageModel.lastReferenceDeltaE }
        set { referenceImageModel.lastReferenceDeltaE = newValue }
    }
    public var referenceDragStartOffset: CGSize? {
        get { referenceImageModel.referenceDragStartOffset }
        set { referenceImageModel.referenceDragStartOffset = newValue }
    }
    public var referenceZoomAtGestureStart: Double? {
        get { referenceImageModel.referenceZoomAtGestureStart }
        set { referenceImageModel.referenceZoomAtGestureStart = newValue }
    }
    public var referenceLastViewportSize: CGSize {
        get { referenceImageModel.referenceLastViewportSize }
        set { referenceImageModel.referenceLastViewportSize = newValue }
    }
    public var referenceLastFittedSize: CGSize {
        get { referenceImageModel.referenceLastFittedSize }
        set { referenceImageModel.referenceLastFittedSize = newValue }
    }
    public var isReferenceDropTargeted: Bool {
        get { referenceImageModel.isReferenceDropTargeted }
        set { referenceImageModel.isReferenceDropTargeted = newValue }
    }
    public var referenceSamplingBitmap: ReferenceSamplingBitmap? {
        referenceImageModel.referenceSamplingBitmap
    }
    public var onOpenReferencePanelRequested: (() -> Void)? {
        get { referenceImageModel.onOpenReferencePanelRequested }
        set { referenceImageModel.onOpenReferencePanelRequested = newValue }
    }

    public func openReferencePanel() { referenceImageModel.openReferencePanel() }
    public func resetReferenceView() { referenceImageModel.resetReferenceView() }

    public static func clampedReferencePanOffset(
        _ offset: CGSize,
        fittedSize: CGSize,
        zoom: Double,
        viewportSize: CGSize
    ) -> CGSize {
        ReferenceImageModel.clampedReferencePanOffset(offset, fittedSize: fittedSize, zoom: zoom, viewportSize: viewportSize)
    }

    @discardableResult
    public func loadReferenceImage(from url: URL, persistBookmark: Bool = true) -> Bool {
        referenceImageModel.loadReferenceImage(from: url, persistBookmark: persistBookmark)
    }

    public func loadReferenceImageAsync(from url: URL, persistBookmark: Bool = true) {
        referenceImageModel.loadReferenceImageAsync(from: url, persistBookmark: persistBookmark)
    }

    public func loadReferenceImage(_ image: NSImage, sourceURL: URL? = nil, persistBookmark: Bool = false) {
        referenceImageModel.loadReferenceImage(image, sourceURL: sourceURL, persistBookmark: persistBookmark)
    }

    public func setReferenceSamplingBitmapForTesting(_ bitmap: ReferenceSamplingBitmap) {
        referenceImageModel.setReferenceSamplingBitmapForTesting(bitmap)
    }

    public func restoreSavedReferenceImageIfAvailable() {
        referenceImageModel.restoreSavedReferenceImageIfAvailable()
    }

    public func restoreSavedReferenceImageAsync() {
        referenceImageModel.restoreSavedReferenceImageAsync()
    }

    public func evictReferenceCachesOnPanelClose() {
        referenceImageModel.evictDisplayCachesOnPanelClose()
    }

    public var referenceToneCacheRevision: UInt64 {
        referenceImageModel.toneCacheRevision
    }

    public func cachedDisplayReferenceCGImage(for mode: ReferenceToneMode) -> CGImage? {
        referenceImageModel.cachedDisplayReferenceCGImage(for: mode)
    }

    public func prepareReferenceToneImageAsync(for mode: ReferenceToneMode) {
        referenceImageModel.prepareDisplayReferenceCGImageAsync(for: mode)
    }

    public func displayReferenceCGImage(for mode: ReferenceToneMode) -> CGImage? {
        referenceImageModel.displayReferenceCGImage(for: mode)
    }

    public nonisolated static func displayP3ToLinear(_ c: Double) -> Double {
        ReferenceImageModel.displayP3ToLinear(c)
    }

    public nonisolated static func linearToDisplayP3(_ c: Double) -> Double {
        ReferenceImageModel.linearToDisplayP3(c)
    }

    public nonisolated static func deltaECIE76DisplayP3(
        r1: Float, g1: Float, b1: Float, r2: Float, g2: Float, b2: Float
    ) -> Double {
        ReferenceImageModel.deltaECIE76DisplayP3(r1: r1, g1: g1, b1: b1, r2: r2, g2: g2, b2: b2)
    }

    // MARK: - Derived Properties

    public var activeCanvasSize: CGSize {
        if cachedCanvasSize.width > 0 && cachedCanvasSize.height > 0 {
            return cachedCanvasSize
        }
        return canvasPreset.pixelSize
    }

    public var gravityAngleDegrees: Double {
        min(hypot(Double(gravityX), Double(gravityY)), 1.0) * 45.0
    }

    public var gravityTiltFraction: Float {
        min(max(Float(gravityAngleDegrees / 45.0), 0.0), 1.0)
    }

    public var wetOnWetFlowEnabled: Bool {
        get { dryingPaused }
        set { dryingPaused = newValue }
    }

    public var activeDisplayRecipeColor: Color {
        if activeRecipe.isCleanWater {
            return Color(.displayP3, red: 0.78, green: 0.90, blue: 0.98, opacity: 0.85)
        }
        if hasCustomSampledSwatch {
            return activeRecipeSwatchColor
        }
        return Color(
            .displayP3,
            red: Double(min(max(telemetryActiveRecipeR, 0), 1)),
            green: Double(min(max(telemetryActiveRecipeG, 0), 1)),
            blue: Double(min(max(telemetryActiveRecipeB, 0), 1)),
            opacity: 1.0
        )
    }

    public var activeSwatchColor: Color { activeDisplayRecipeColor }

    /// Optional curated/saved artistic display name for the active mixture (e.g., «Lavado de cielo»
    /// or a user-renamed saved well). Cleared automatically whenever a pure pigment or new raw blend is applied.
    public private(set) var activeNamedRecipeTitle: String? = nil

    public var activeRecipeTitle: String {
        if activeRecipe.isCleanWater {
            return StudioL10n.string("Agua limpia")
        }
        if let named = activeNamedRecipeTitle, !named.isEmpty {
            return named
        }
        let comps = activeRecipe.topComponents
        if comps.isEmpty {
            return StudioL10n.string("Agua limpia")
        }
        if comps.count == 1, let meta = pigmentMetadata(forSlot: comps[0].slot) {
            return meta.name
        }
        let names = comps.prefix(2).compactMap { pigmentMetadata(forSlot: $0.slot)?.code }
        return names.isEmpty
            ? StudioL10n.string("Mezcla activa")
            : StudioL10n.string("Mezcla · \(names.joined(separator: " + "))")
    }

    public var activeRecipeSubtitle: String {
        let waterPercent = Int((brushWater * 100).rounded())
        if activeRecipe.isCleanWater {
            return StudioL10n.string("Vaso de agua · \(waterPercent)% humedad")
        }
        let comps = activeRecipe.topComponents
        if comps.count == 1, let meta = pigmentMetadata(forSlot: comps[0].slot) {
            return StudioL10n.string("\(meta.code) · \(waterPercent)% agua")
        }
        return comps.map { comp in
            let code = pigmentMetadata(forSlot: comp.slot)?.code ?? "S\(comp.slot + 1)"
            return "\(code) \(Int((comp.fraction * 100).rounded()))%"
        }.joined(separator: " · ")
    }

    public var pausedWetLayerCount: Int {
        layers.filter { $0.wetStatus == .wetPaused }.count
    }

    public var showsLayerMemoryAdvisory: Bool {
        layers.count > 12 || pausedWetLayerCount > 3
    }

    public var activeLayer: LayerItem? {
        guard activeLayerIndex >= 0, activeLayerIndex < layers.count else {
            return layers.first
        }
        return layers[activeLayerIndex]
    }

    // MARK: - Engine Lifecycle & GPU Recovery

    /// Invoked immediately after `CanvasNSView` attaches the Rust Metal engine and syncs config.
    public func handleEngineAttached() {
        documentController.handleEngineAttached()
        if isBrushGalleryOpen {
            ensureBrushPreviewsLoaded(for: selectedGalleryCategory.tools)
        }
        if referenceImageModel.isReferenceWindowOpen && referenceImage == nil {
            restoreSavedReferenceImageAsync()
        }
    }

    /// Safely recreates the underlying Rust Metal engine after GPU device loss or FFI panic poisoning
    /// without losing unsaved UI state, current document URL, active tool/palette, or preferences.
    @discardableResult
    public func recreateGraphicsEngine() -> Result<Void, EngineError> {
        let result: Result<Void, EngineError>
        if let recreateHook = onRecreateEngineRequested {
            result = recreateHook()
        } else {
            result = engineBridge.recreateAttachedEngine(canvasPreset: canvasPreset)
        }

        switch result {
        case .success:
            documentController.dismissErrorAlert()
            syncEngineConfiguration()
            invalidateBrushPreviews(debounceMilliseconds: 40)
            showToast(
                message: StudioL10n.string("Motor gráfico recreado"),
                detail: StudioL10n.string("La configuración del estudio se ha conservado")
            )
        case .failure(let error):
            documentController.reportEngineHealthFailure(error)
        }
        return result
    }

    public func prepareForCleanTermination() {
        brushSettings.flushPendingToolMemoryPersistence()
        cancelPendingBrushPreviewWork()
        chrome.cancelPendingTasks()
        referenceImageModel.stopAccessingSecurityScopedResource()
        documentController.prepareForCleanTermination()
    }

    // MARK: - Brush Previews & Quick Controls

    private func cancelPendingBrushPreviewWork() {
        brushPreviewTask?.cancel()
        brushPreviewTask = nil
        deferredBrushPreviewBatch = nil
    }

    private func resumeDeferredBrushPreviewsIfNeeded() {
        guard !isActivelyPainting,
              isBrushGalleryOpen,
              engineBridge.isAttached,
              let deferred = deferredBrushPreviewBatch else {
            return
        }
        deferredBrushPreviewBatch = nil
        guard deferred.generation == brushPreviewGeneration else { return }
        scheduleBrushPreviewBatch(
            tools: deferred.tools,
            generation: deferred.generation,
            debounceMilliseconds: 0
        )
    }

    public func ensureBrushPreviewsLoaded(for tools: [ToolChoice]? = nil) {
        guard engineBridge.isAttached else { return }
        let generation = brushPreviewGeneration
        let requested = tools ?? ToolChoice.allCases
        let staleTools = requested.filter { tool in
            brushPreviews[tool] == nil || brushPreviewRenderedGeneration[tool] != generation
        }
        guard !staleTools.isEmpty else { return }

        scheduleBrushPreviewBatch(tools: staleTools, generation: generation, debounceMilliseconds: 0)
    }

    public func invalidateBrushPreviews(debounceMilliseconds: UInt64 = 140) {
        brushPreviewGeneration &+= 1
        cancelPendingBrushPreviewWork()
        guard engineBridge.isAttached, isBrushGalleryOpen else { return }

        var priorityTools: [ToolChoice] = [selectedTool]
        for tool in selectedGalleryCategory.tools where !priorityTools.contains(tool) {
            priorityTools.append(tool)
        }
        scheduleBrushPreviewBatch(
            tools: priorityTools,
            generation: brushPreviewGeneration,
            debounceMilliseconds: debounceMilliseconds
        )
    }

    private func scheduleBrushPreviewBatch(
        tools: [ToolChoice],
        generation: UInt64,
        debounceMilliseconds: UInt64
    ) {
        brushPreviewTask?.cancel()
        brushPreviewTask = nil
        if isActivelyPainting {
            deferredBrushPreviewBatch = (tools: tools, generation: generation)
            return
        }
        deferredBrushPreviewBatch = nil
        brushPreviewTask = Task { [weak self] in
            if debounceMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(debounceMilliseconds))
            }
            for idx in tools.indices {
                guard !Task.isCancelled, let self else { return }
                guard self.engineBridge.isAttached, self.brushPreviewGeneration == generation else { return }

                // Event-driven deferral: park remaining tools instead of polling `Task.sleep(32ms)`.
                // `chrome.onStrokeEnded` resumes the batch immediately on pen-up.
                if self.isActivelyPainting {
                    self.deferredBrushPreviewBatch = (
                        tools: Array(tools[idx...]),
                        generation: generation
                    )
                    return
                }

                let tool = tools[idx]
                await Task.yield()
                guard !Task.isCancelled, self.brushPreviewGeneration == generation else { return }
                if self.isActivelyPainting {
                    self.deferredBrushPreviewBatch = (
                        tools: Array(tools[idx...]),
                        generation: generation
                    )
                    return
                }
                if self.brushPreviewRenderedGeneration[tool] == generation && self.brushPreviews[tool] != nil {
                    continue
                }

                guard let raw = self.engineBridge.renderBrushPreviewRGBA8(
                    tool: tool,
                    width: Self.brushPreviewWidth,
                    height: Self.brushPreviewHeight
                ) else {
                    continue
                }

                let image = await Self.buildRetinaPreviewImageOffMain(
                    rgba8Data: raw.data,
                    width: raw.width,
                    height: raw.height
                )

                guard !Task.isCancelled, self.brushPreviewGeneration == generation else { return }
                if let image {
                    self.brushPreviews[tool] = image
                    self.brushPreviewRenderedGeneration[tool] = generation
                }

                try? await Task.sleep(for: .milliseconds(2))
            }
        }
    }

    private nonisolated static func buildRetinaPreviewImageOffMain(
        rgba8Data: Data,
        width: Int,
        height: Int
    ) async -> CGImage? {
        EngineBridge.makeDisplayP3Image(rgba8Data: rgba8Data, width: width, height: height)
    }

    public func requestPhysicalCanvasSample() {
        if let handler = onRequestCanvasSample {
            handler()
        } else {
            showToast(
                message: StudioL10n.string("Muestreo físico (I)"),
                detail: StudioL10n.string("Mantén pulsada la tecla I y haz clic sobre el soporte")
            )
        }
    }

    public func selectQuickStrokeStyle(_ style: Int) {
        switch style {
        case 0:
            selectTool(selectedTool == .watercolorMop ? .watercolorRound : .watercolorMop)
        case 1:
            selectTool(selectedTool == .graphite2B ? .watercolorDryBristle : .graphite2B)
        case 2:
            toggleBrushGallery()
        default:
            break
        }
    }

    // MARK: - Pigments, Saved Mixtures, Reference Matcher & Mixing Tray

    private static func loadSavedMixtures(from defaults: UserDefaults) -> [SavedMixtureSlot?] {
        guard let data = defaults.data(forKey: savedMixturesDefaultsKey),
              let decoded = try? JSONDecoder().decode([SavedMixtureSlot?].self, from: data) else {
            return Array(repeating: nil, count: savedMixtureSlotCount)
        }
        var normalized: [SavedMixtureSlot?] = Array(repeating: nil, count: savedMixtureSlotCount)
        for (idx, item) in decoded.prefix(savedMixtureSlotCount).enumerated() {
            normalized[idx] = item
        }
        return normalized
    }

    private func persistSavedMixtures() {
        if let data = try? JSONEncoder().encode(savedMixtures) {
            userDefaults.set(data, forKey: Self.savedMixturesDefaultsKey)
        }
    }

    public func pigmentMetadata(forSlot slot: Int) -> PigmentMetadata? {
        if slot >= 0 && slot < factoryPigments.count {
            return factoryPigments[slot]
        }
        return customPigments[slot]
    }

    public func visibleFactoryPigments() -> [PigmentMetadata] {
        selectedPigmentSet.pigmentIndices.compactMap { idx in
            idx < factoryPigments.count ? factoryPigments[idx] : nil
        }
    }

    private static func starterRecentPaletteColors(catalog: [PigmentMetadata]) -> [RecentPaletteColor] {
        guard !catalog.isEmpty else { return [] }
        let starterIDs = ["janes_grey", "sky_wash", "landscape_olive"]
        let defaultPaper = (r: 0.960, g: 0.955, b: 0.935)
        return starterIDs.compactMap { id in
            guard let mix = CuratedSimpleMix.catalog.first(where: { $0.id == id }) else { return nil }
            let p3 = mix.previewDisplayP3(catalog: catalog, paperP3: defaultPaper)
            return RecentPaletteColor(
                title: mix.fullName,
                recipe: mix.recipe,
                previewR: p3.r,
                previewG: p3.g,
                previewB: p3.b
            )
        }
    }

    private func refreshActiveSwatchFromEngineIfAttached() {
        guard !activeRecipe.isCleanWater,
              let painted = engineBridge.previewRecipesDisplayP3([activeRecipe])?.first else { return }
        activeRecipeSwatchColor = Color(
            .displayP3,
            red: Double(painted.r),
            green: Double(painted.g),
            blue: Double(painted.b),
            opacity: 1.0
        )
        hasCustomSampledSwatch = true
    }

    /// Display P3 colors the brush will actually paint for `recipes`, using the engine's exact
    /// spectral Kubelka-Munk preview. Falls back to the RGB Beer-Lambert approximation only when the
    /// engine is unattached or leased for background I/O.
    public func paintPreviewDisplayP3(for recipes: [PigmentRecipeModel]) -> [(r: Float, g: Float, b: Float)] {
        if let exact = engineBridge.previewRecipesDisplayP3(recipes), exact.count == recipes.count {
            return exact
        }
        let approximate = KidneyGradientSampler.approximateEvaluator(
            catalog: factoryPigments,
            customPigments: customPigments,
            paperP3: activePaperDisplayP3()
        )
        return approximate(recipes)
    }

    public func paintPreviewDisplayP3(for recipe: PigmentRecipeModel) -> (r: Float, g: Float, b: Float) {
        paintPreviewDisplayP3(for: [recipe]).first ?? (0.5, 0.5, 0.5)
    }

    public func paintPreviewColor(for recipe: PigmentRecipeModel) -> Color {
        let p = paintPreviewDisplayP3(for: recipe)
        return Color(.displayP3, red: Double(p.r), green: Double(p.g), blue: Double(p.b), opacity: 1.0)
    }

    /// Batch evaluator handed to the kidney gradient so disc, loupe and brush share one color model.
    public var recipeColorEvaluator: KidneyRecipeColorEvaluator {
        { [weak self] recipes in
            self?.paintPreviewDisplayP3(for: recipes) ?? recipes.map { _ in (0.5, 0.5, 0.5) }
        }
    }

    public var activeRecipeDisplayP3Components: (r: Float, g: Float, b: Float) {
        resolvedPreviewRGB(for: activeRecipe)
    }

    private func recordPreviousRecipeIfDistinct(
        previousRecipe: PigmentRecipeModel,
        previousTitle: String,
        previousRGB: (Float, Float, Float),
        nextRecipe: PigmentRecipeModel,
        nextRGB: (Float, Float, Float)
    ) {
        guard !previousRecipe.isCleanWater else { return }
        let candidate = RecentPaletteColor(
            title: previousTitle,
            recipe: previousRecipe,
            previewR: previousRGB.0,
            previewG: previousRGB.1,
            previewB: previousRGB.2
        )
        let incoming = RecentPaletteColor(
            title: activeRecipeTitle,
            recipe: nextRecipe,
            previewR: nextRGB.0,
            previewG: nextRGB.1,
            previewB: nextRGB.2
        )
        guard !candidate.isVisuallyEquivalent(to: incoming) else { return }

        var updated = recentPaletteColors.filter { !$0.isVisuallyEquivalent(to: candidate) && !$0.isVisuallyEquivalent(to: incoming) }
        updated.insert(candidate, at: 0)
        if updated.count > Self.maxRecentPaletteColors {
            updated = Array(updated.prefix(Self.maxRecentPaletteColors))
        }
        recentPaletteColors = updated
    }

    public func selectPigmentWell(slot: Int) {
        if !selectedTool.usesPigmentLoad {
            selectTool(lastWatercolorPaintTool)
        }
        let targetLoad = brushLoad < 0.15 ? max(selectedTool.defaultLoad, 0.72) : brushLoad
        let targetWater = brushWater < 0.08 ? selectedTool.defaultWater : brushWater
        let recipe = PigmentRecipeModel.single(slot: slot, water: targetWater, load: targetLoad)
        applyRecipe(recipe, customSwatch: pigmentMetadata(forSlot: slot)?.swatchColor)
    }

    public func selectCuratedMix(_ mix: CuratedSimpleMix) {
        if !selectedTool.usesPigmentLoad {
            selectTool(lastWatercolorPaintTool)
        }
        applyRecipe(mix.recipe, customSwatch: paintPreviewColor(for: mix.recipe), namedTitle: mix.fullName)
    }

    public func blendPigmentIntoActiveRecipe(slot: Int, ratio: Float = 0.35) {
        guard slot >= 0 && slot < PigmentRecipeModel.slotCount else { return }
        let added = PigmentRecipeModel.single(
            slot: slot,
            water: max(brushWater, 0.55),
            load: max(brushLoad, 0.68)
        )
        let meta = pigmentMetadata(forSlot: slot)
        blendRecipeIntoActiveRecipe(added, ratio: ratio, addedLabel: meta?.shortDisplayName ?? meta?.code)
    }

    public func blendRecipeIntoActiveRecipe(
        _ added: PigmentRecipeModel,
        ratio: Float = 0.35,
        addedLabel: String? = nil
    ) {
        guard !added.isCleanWater else { return }
        if !selectedTool.usesPigmentLoad {
            selectTool(lastWatercolorPaintTool)
        }
        if activeRecipe.isCleanWater {
            let p3 = paintPreviewDisplayP3(for: added)
            let color = Color(.displayP3, red: Double(p3.r), green: Double(p3.g), blue: Double(p3.b), opacity: 1.0)
            applyRecipe(added, customSwatch: color)
            return
        }

        let r = min(max(ratio.isFinite ? ratio : 0.35, 0.08), 0.75)
        let keep = 1.0 - r
        let curTotal = max(activeRecipe.totalWeight, 1e-4)
        let addTotal = max(added.totalWeight, 1e-4)

        var blendedSlots = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        for i in 0..<PigmentRecipeModel.slotCount {
            blendedSlots[i] = keep * (activeRecipe.slots[i] / curTotal) + r * (added.slots[i] / addTotal)
        }

        // Keep top 4 physical pigment slots cleanly normalized so mixtures stay crisp and non-muddy
        let topSlots = blendedSlots.enumerated()
            .filter { $0.element >= 0.03 }
            .sorted { $0.element > $1.element }
            .prefix(4)
        var cleanSlots = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        let topSum = max(topSlots.reduce(Float(0)) { $0 + $1.element }, 1e-4)
        for entry in topSlots {
            cleanSlots[entry.offset] = entry.element / topSum
        }

        let water = activeRecipe.water * keep + added.water * r
        let load = max(activeRecipe.load * keep + added.load * r, 0.30)
        let blended = PigmentRecipeModel(slots: cleanSlots, water: water, load: load)
        let p3 = paintPreviewDisplayP3(for: blended)
        let color = Color(.displayP3, red: Double(p3.r), green: Double(p3.g), blue: Double(p3.b), opacity: 1.0)
        applyRecipe(blended, customSwatch: color)

        if let addedLabel, !addedLabel.isEmpty {
            showToast(
                message: StudioL10n.string("Toque de \(addedLabel) mezclado"),
                detail: activeRecipeSubtitle,
                swatch: (p3.r, p3.g, p3.b)
            )
        }
    }

    public func applyKidneyGradientSample(_ sample: KidneyGradientSample) {
        if sample.isCleanWater {
            rinseBrush()
            return
        }
        if !selectedTool.usesPigmentLoad {
            selectTool(lastWatercolorPaintTool)
        }
        applyRecipe(sample.recipe, customSwatch: sample.achievedColor)
    }

    public func selectRecentPaletteColor(_ item: RecentPaletteColor) {
        if !selectedTool.usesPigmentLoad {
            selectTool(lastWatercolorPaintTool)
        }
        let preservedName: String? = {
            let trimmed = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("Mezcla · "),
                  !trimmed.hasPrefix("Mix · ") else { return nil }
            return trimmed
        }()
        applyRecipe(item.recipe, customSwatch: item.swatchColor, namedTitle: preservedName)
    }

    public func applyRecipe(
        _ recipe: PigmentRecipeModel,
        customSwatch: Color? = nil,
        namedTitle: String? = nil
    ) {
        let previousRecipe = activeRecipe
        let previousTitle = activeRecipeTitle
        let previousRGB = resolvedPreviewRGB(for: previousRecipe)

        activeRecipe = recipe
        activeNamedRecipeTitle = recipe.isCleanWater ? nil : namedTitle
        // NOTE: never follow this with `setPigmentIndex` — `engine_set_pigment` replaces the brush
        // recipe with a single pigment and would silently collapse every mixture.
        engineBridge.setPigmentRecipe(recipe)
        brushWater = recipe.water
        brushLoad = recipe.load

        // What you see is what you paint: prefer the engine's own spectral preview of the recipe;
        // `customSwatch` is only a fallback while the engine is unattached (tests, cold launch).
        if recipe.isCleanWater {
            hasCustomSampledSwatch = false
        } else if let painted = engineBridge.previewRecipesDisplayP3([recipe])?.first {
            activeRecipeSwatchColor = Color(
                .displayP3,
                red: Double(painted.r),
                green: Double(painted.g),
                blue: Double(painted.b),
                opacity: 1.0
            )
            hasCustomSampledSwatch = true
        } else if let swatch = customSwatch {
            activeRecipeSwatchColor = swatch
            hasCustomSampledSwatch = true
        } else {
            hasCustomSampledSwatch = false
        }

        let nextRGB = resolvedPreviewRGB(for: recipe)
        if !recipe.isCleanWater {
            recordPreviousRecipeIfDistinct(
                previousRecipe: previousRecipe,
                previousTitle: previousTitle,
                previousRGB: previousRGB,
                nextRecipe: recipe,
                nextRGB: nextRGB
            )
        }

        invalidateBrushPreviews()
    }

    private func resolvedPreviewRGB(for recipe: PigmentRecipeModel) -> (Float, Float, Float) {
        if recipe.isCleanWater {
            return (0.78, 0.90, 0.98)
        }
        if hasCustomSampledSwatch,
           let ns = NSColor(activeRecipeSwatchColor).usingColorSpace(.displayP3) {
            return (
                Float(min(max(ns.redComponent, 0), 1)),
                Float(min(max(ns.greenComponent, 0), 1)),
                Float(min(max(ns.blueComponent, 0), 1))
            )
        }
        if engineBridge.isAttached {
            let t = engineBridge.pollTelemetry()
            return (t.activeRecipeR, t.activeRecipeG, t.activeRecipeB)
        }
        let total = recipe.totalWeight
        guard total > 1e-4 else { return (0.78, 0.90, 0.98) }
        var logR = 0.0
        var logG = 0.0
        var logB = 0.0
        for (slot, weight) in recipe.slots.enumerated() where weight > 1e-4 {
            let frac = Double(weight / total)
            if let meta = pigmentMetadata(forSlot: slot) {
                logR += frac * log(max(Double(meta.previewR), 0.03))
                logG += frac * log(max(Double(meta.previewG), 0.03))
                logB += frac * log(max(Double(meta.previewB), 0.03))
            }
        }
        let strength = Double(min(max(recipe.load * (1.0 - recipe.water * 0.35), 0.20), 1.0))
        let r = Float(min(max(0.96 * exp(logR * strength), 0.02), 1.0))
        let g = Float(min(max(0.95 * exp(logG * strength), 0.02), 1.0))
        let b = Float(min(max(0.93 * exp(logB * strength), 0.02), 1.0))
        return (r, g, b)
    }

    private func nextMonotonicMixtureTimestamp() -> Double {
        let now = Date().timeIntervalSinceReferenceDate
        let currentMax = savedMixtures.compactMap { $0?.lastUsedTimestamp }.max() ?? 0.0
        return max(now, currentMax + 0.001)
    }

    private func pigmentWeightsByStableKey(for recipe: PigmentRecipeModel) -> [String: Float] {
        var keyed: [String: Float] = [:]
        for (slot, weight) in recipe.slots.enumerated() where weight.isFinite && weight > 1e-4 {
            let key = pigmentMetadata(forSlot: slot)?.stableKey ?? "slot:\(slot)"
            keyed[key, default: 0.0] += weight
        }
        return keyed
    }

    @discardableResult
    public func saveActiveMixture(into slotIndex: Int? = nil) -> Int? {
        guard !activeRecipe.isCleanWater else {
            showToast(
                message: StudioL10n.string("Prepara un pigmento antes de guardar"),
                detail: StudioL10n.string("El útil tiene agua limpia")
            )
            return nil
        }
        let target: Int
        if let explicit = slotIndex {
            guard explicit >= 0 && explicit < Self.savedMixtureSlotCount else { return nil }
            target = explicit
        } else if let firstEmpty = savedMixtures.firstIndex(where: { $0 == nil }) {
            target = firstEmpty
        } else {
            var lruIndex = 0
            var lruTimestamp = Double.greatestFiniteMagnitude
            for idx in 0..<Self.savedMixtureSlotCount {
                let ts = savedMixtures[idx]?.lastUsedTimestamp ?? -Double.greatestFiniteMagnitude
                if ts < lruTimestamp {
                    lruTimestamp = ts
                    lruIndex = idx
                }
            }
            target = lruIndex
        }

        let replacedName = savedMixtures[target]?.name
        let (r, g, b) = resolvedPreviewRGB(for: activeRecipe)
        let entry = SavedMixtureSlot(
            id: target,
            name: activeRecipeTitle,
            recipe: activeRecipe,
            previewR: r,
            previewG: g,
            previewB: b,
            pigmentWeightsByKey: pigmentWeightsByStableKey(for: activeRecipe),
            lastUsedTimestamp: nextMonotonicMixtureTimestamp()
        )
        savedMixtures[target] = entry
        persistSavedMixtures()

        if let oldName = replacedName {
            showToast(
                message: StudioL10n.string("Pocillo \(target + 1) reemplazado"),
                detail: StudioL10n.string("Reemplazó «\(oldName)»"),
                swatch: (r, g, b)
            )
        } else {
            showToast(
                message: StudioL10n.string("Mezcla guardada · pocillo \(target + 1)"),
                detail: entry.name,
                swatch: (r, g, b)
            )
        }
        return target
    }

    @discardableResult
    public func loadSavedMixture(at index: Int) -> Bool {
        guard index >= 0 && index < Self.savedMixtureSlotCount,
              var saved = savedMixtures[index] else {
            return false
        }
        saved.lastUsedTimestamp = nextMonotonicMixtureTimestamp()
        savedMixtures[index] = saved
        persistSavedMixtures()

        if !selectedTool.usesPigmentLoad {
            selectTool(lastWatercolorPaintTool)
        }
        let resolved = saved.resolvedRecipe(catalog: factoryPigments, customPigments: customPigments)
        applyRecipe(resolved, customSwatch: saved.swatchColor, namedTitle: saved.name)
        showToast(
            message: StudioL10n.string("Mezcla cargada · pocillo \(index + 1)"),
            detail: saved.name,
            swatch: (saved.previewR, saved.previewG, saved.previewB)
        )
        return true
    }

    public func clearSavedMixture(at index: Int) {
        guard index >= 0 && index < Self.savedMixtureSlotCount else { return }
        guard savedMixtures[index] != nil else { return }
        savedMixtures[index] = nil
        persistSavedMixtures()
        showToast(message: StudioL10n.string("Pocillo \(index + 1) vaciado"), detail: nil)
    }

    public func renameSavedMixture(at index: Int, name: String) {
        guard index >= 0 && index < Self.savedMixtureSlotCount, var existing = savedMixtures[index] else {
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        existing.name = String(trimmed.prefix(24))
        savedMixtures[index] = existing
        persistSavedMixtures()
    }

    public func setLimitedHarmonyEnabled(_ enabled: Bool) {
        isLimitedHarmonyEnabled = enabled
    }

    public func isPigmentInActiveHarmony(slot: Int) -> Bool {
        guard isLimitedHarmonyEnabled else { return true }
        let harmonySlots: Set<Int> = switch selectedPigmentSet {
        case .classic14, .limitedTriad: [0, 1, 6, 2]
        case .earthBotanical: [0, 4, 10, 9]
        }
        return harmonySlots.contains(slot)
    }

    public func depositPigmentOnTray(slot: Int, x: Float? = nil, y: Float? = nil) {
        guard slot >= 0 && slot < PigmentRecipeModel.slotCount else { return }
        let fallbackCenters: [(Float, Float)] = [
            (72.96, 128.0),
            (190.72, 128.0),
            (321.28, 128.0),
            (439.04, 128.0),
            (256.0, 373.76),
        ]
        let fetchedCenters = EngineBridge.mixingTrayWellCenters()
        let wellCenters = fetchedCenters.isEmpty ? fallbackCenters : fetchedCenters

        let chosen: (Float, Float)
        if let x, let y, x.isFinite, y.isFinite {
            let snapped = EngineBridge.snapMixingTrayPoint(x: x, y: y)
            chosen = (snapped.x, snapped.y)
        } else {
            chosen = wellCenters[nextTrayWellIndex % wellCenters.count]
            nextTrayWellIndex += 1
        }

        let depositWater = min(max(brushWater, 0.50), 0.90)
        let depositLoad = min(max(brushLoad, 0.78), 1.0)
        engineBridge.depositPigmentOnTray(
            slot: UInt32(slot),
            x: chosen.0,
            y: chosen.1,
            water: depositWater,
            load: depositLoad
        )

        if engineBridge.isAttached {
            let updated = engineBridge.activePigmentRecipe()
            applyRecipe(updated, customSwatch: pigmentMetadata(forSlot: slot)?.swatchColor)
        } else {
            let single = PigmentRecipeModel.single(slot: slot, water: depositWater, load: depositLoad)
            applyRecipe(single, customSwatch: pigmentMetadata(forSlot: slot)?.swatchColor)
        }
        markDocumentDirty()
        markMixingTrayDirty()
        refreshMixingTrayImage()
        refreshTelemetrySoon()

        if let meta = pigmentMetadata(forSlot: slot) {
            showToast(
                message: StudioL10n.string("Depositado en porcelana"),
                detail: "\(meta.name) (\(meta.code))",
                swatch: (meta.previewR, meta.previewG, meta.previewB)
            )
        }
    }

    public func snapMixingTrayPoint(x: Float, y: Float) -> (x: Float, y: Float, wellID: UInt32) {
        EngineBridge.snapMixingTrayPoint(x: x, y: y)
    }

    public func commitMixingTrayStroke() {
        engineBridge.commitMixingTrayStroke()
        refreshTelemetrySoon()
    }

    public func activePaperDisplayP3() -> (r: Double, g: Double, b: Double) {
        let base: (Double, Double, Double) = switch supportKind {
        case .coldPress: (0.960, 0.955, 0.935)
        case .rough: (0.950, 0.942, 0.920)
        case .hotPress: (0.975, 0.974, 0.965)
        case .warmCream: (0.955, 0.925, 0.855)
        }
        let warmthDelta = Double(supportWarmth - supportKind.defaultWarmth)
        let r = min(max(base.0 + warmthDelta * 0.012, 0.82), 0.995)
        let g = min(max(base.1 - warmthDelta * 0.018, 0.78), 0.995)
        let b = min(max(base.2 - warmthDelta * 0.060, 0.70), 0.995)
        return (r, g, b)
    }

    public func matchPhysicalRecipeDetailed(
        displayP3Red r: Float,
        green g: Float,
        blue b: Float
    ) -> (recipe: PigmentRecipeModel, achievedP3: (Float, Float, Float), deltaE: Double) {
        ReferenceImageModel.matchPhysicalRecipeDetailed(
            displayP3Red: r,
            green: g,
            blue: b,
            paperP3: activePaperDisplayP3(),
            factoryPigments: factoryPigments,
            allowOpaqueWhite: selectedTool == .gouacheOpaque
        )
    }

    public func matchPhysicalRecipe(displayP3Red r: Float, green g: Float, blue b: Float) -> PigmentRecipeModel {
        matchPhysicalRecipeDetailed(displayP3Red: r, green: g, blue: b).recipe
    }

    @discardableResult
    public func sampleReferenceColor(atNormalized point: CGPoint) -> (r: Float, g: Float, b: Float)? {
        guard let avg = referenceImageModel.sampleAverage5x5(atNormalized: point) else {
            return nil
        }
        applyReferenceSampledColor(displayP3Red: avg.r, green: avg.g, blue: avg.b)
        return avg
    }

    public func applyReferenceSampledColor(displayP3Red r: Float, green g: Float, blue b: Float) {
        let clampedR = min(max(r.isFinite ? r : 0.5, 0.0), 1.0)
        let clampedG = min(max(g.isFinite ? g : 0.5, 0.0), 1.0)
        let clampedB = min(max(b.isFinite ? b : 0.5, 0.0), 1.0)
        lastReferenceSampledColor = Color(
            .displayP3,
            red: Double(clampedR),
            green: Double(clampedG),
            blue: Double(clampedB),
            opacity: 1.0
        )

        if !selectedTool.usesPigmentLoad {
            selectTool(lastWatercolorPaintTool)
        }
        let matched = matchPhysicalRecipeDetailed(
            displayP3Red: clampedR,
            green: clampedG,
            blue: clampedB
        )

        var achievedRGB = matched.achievedP3
        if engineBridge.isAttached {
            engineBridge.setPigmentRecipe(matched.recipe)
            let snap = engineBridge.pollTelemetry()
            achievedRGB = (snap.activeRecipeR, snap.activeRecipeG, snap.activeRecipeB)
        }

        let achievedColor = Color(
            .displayP3,
            red: Double(achievedRGB.0),
            green: Double(achievedRGB.1),
            blue: Double(achievedRGB.2),
            opacity: 1.0
        )
        let deltaE = Self.deltaECIE76DisplayP3(
            r1: clampedR, g1: clampedG, b1: clampedB,
            r2: achievedRGB.0, g2: achievedRGB.1, b2: achievedRGB.2
        )

        lastReferenceAchievedColor = achievedColor
        lastReferenceDeltaE = deltaE

        applyRecipe(matched.recipe, customSwatch: achievedColor)
        let formattedDeltaE = deltaE.formatted(.number.precision(.fractionLength(1)))
        showToast(
            message: StudioL10n.string("Receta física (ΔE \(formattedDeltaE))"),
            detail: activeRecipeSubtitle,
            swatch: achievedRGB
        )
    }

    public func defineCustomPigment(
        slot: Int,
        displayP3Red r: Float,
        green g: Float,
        blue b: Float,
        opacity: CustomOpacityChoice,
        name: String
    ) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCustomName = !cleanName.isEmpty
        let slotNumber = slot - 13
        let finalName = hasCustomName ? cleanName : StudioL10n.string("Tono personal \(slotNumber)")
        let ok = engineBridge.setCustomPigment(
            slot: UInt32(slot),
            r: r,
            g: g,
            b: b,
            opacity: opacity,
            name: finalName
        )
        guard ok else { return }

        let transparency: Float = switch opacity {
        case .transparent: 0.88
        case .semiOpaque: 0.48
        case .opaque: 0.14
        }
        let meta = PigmentMetadata(
            id: slot,
            name: finalName,
            code: "P\(slotNumber)",
            previewR: r,
            previewG: g,
            previewB: b,
            granulation: opacity == .semiOpaque ? 0.42 : 0.22,
            staining: 0.55,
            transparency: transparency,
            isCustom: true,
            customOpacity: opacity,
            hasUserAssignedName: hasCustomName
        )
        customPigments[slot] = meta
        selectPigmentWell(slot: slot)
        markDocumentDirty()
        markMixingTrayDirty()
        refreshMixingTrayImage()
        showToast(
            message: StudioL10n.string("Pigmento personalizado añadido"),
            detail: "\(finalName) (\(opacity.label))",
            swatch: (r, g, b)
        )
    }

    public func rinseBrush() {
        engineBridge.rinseBrush()
        activeRecipe = .cleanWater(water: 0.78)
        activeNamedRecipeTitle = nil
        hasCustomSampledSwatch = false
        brushWater = 0.78
        brushLoad = 0.0
        invalidateBrushPreviews()
        showToast(
            message: StudioL10n.string("Útil enjuagado en vaso de agua"),
            detail: StudioL10n.string("Carga 0% · agua limpia")
        )
    }

    public func strokeMixingTray(
        x: Float,
        y: Float,
        prevX: Float,
        prevY: Float,
        pressure: Float,
        isStart: Bool,
        mode: MixingTrayModeChoice? = nil
    ) {
        let resolvedMode = mode ?? mixingTrayMode
        engineBridge.strokeMixingTray(
            x: x,
            y: y,
            prevX: prevX,
            prevY: prevY,
            pressure: pressure,
            isStart: isStart,
            mode: resolvedMode
        )

        switch resolvedMode {
        case .mixBrush:
            if engineBridge.isAttached {
                let updated = engineBridge.activePigmentRecipe()
                if !updated.isCleanWater {
                    activeRecipe = updated
                    activeNamedRecipeTitle = nil
                    hasCustomSampledSwatch = false
                    brushWater = updated.water
                    brushLoad = updated.load
                    invalidateBrushPreviews(debounceMilliseconds: 260)
                }
            }
            markDocumentDirty()
            markMixingTrayDirty()
            refreshMixingTrayImage()

        case .waterDropper, .cleanWipe:
            markDocumentDirty()
            markMixingTrayDirty()
            refreshMixingTrayImage()

        case .sampleOnly:
            if engineBridge.isAttached {
                let sampled = engineBridge.activePigmentRecipe()
                activeRecipe = sampled
                activeNamedRecipeTitle = nil
                hasCustomSampledSwatch = false
                brushWater = sampled.water
                brushLoad = sampled.load
                invalidateBrushPreviews(debounceMilliseconds: 180)
            }
            if isStart {
                showToast(
                    message: StudioL10n.string("Receta tomada de la porcelana"),
                    detail: activeRecipeSubtitle
                )
            }
        }
    }

    public func sampleMixingTrayOnly(x: Float, y: Float) {
        let sampled = engineBridge.sampleMixingTray(x: x, y: y)
        applyRecipe(sampled)
        showToast(message: StudioL10n.string("Receta tomada de la porcelana"), detail: activeRecipeSubtitle)
    }

    public func clearMixingTray() {
        engineBridge.clearMixingTray()
        markDocumentDirty()
        markMixingTrayDirty()
        refreshMixingTrayImage()
        showToast(message: StudioL10n.string("Mesa de mezcla limpia"), detail: nil)
    }

    public func markMixingTrayDirty() {
        mixingTrayDirtyGeneration &+= 1
    }

    public func refreshMixingTrayImage(force: Bool = false) {
        if !force {
            guard isPaletteUnfolded else { return }
            if mixingTrayImage != nil && mixingTrayRenderedGeneration == mixingTrayDirtyGeneration {
                return
            }
        }
        if let image = engineBridge.renderMixingTrayImage() {
            mixingTrayImage = image
            mixingTrayRenderedGeneration = mixingTrayDirtyGeneration
            mixingTrayRevision += 1
        }
    }

    @discardableResult
    public func sampleCanvasPhysical(canvasPoint: CGPoint) -> SampledRecipeResultModel? {
        guard !documentController.isFileOperationInProgress else {
            let busy = EngineError.operationAlreadyInProgress()
            showToast(
                message: StudioL10n.string("Muestreo físico no disponible"),
                detail: busy.userFacingDiagnosticDetail
            )
            return nil
        }
        let outcome = engineBridge.sampleCanvasPhysicalWithResult(
            x: Float(canvasPoint.x),
            y: Float(canvasPoint.y)
        )
        switch outcome {
        case .failure(let error):
            showToast(
                message: StudioL10n.string("Muestreo físico no disponible"),
                detail: error.userFacingDiagnosticDetail
            )
            return nil
        case .success(let result):
            if result.usedCustomFallback {
                refreshCustomPigmentsFromEngine()
            }
            if !selectedTool.usesPigmentLoad {
                selectTool(lastWatercolorPaintTool)
            }
            applyRecipe(result.recipe, customSwatch: result.previewColor)
            let formattedDelta = result.perceptualDelta.formatted(.number.precision(.fractionLength(1)))
            let title = result.exactWetSample
                ? StudioL10n.string("Muestreo húmedo exacto")
                : (result.usedCustomFallback
                    ? StudioL10n.string("Tono físico sintetizado")
                    : StudioL10n.string("Muestreo físico seco (ΔE \(formattedDelta))"))
            showToast(
                message: title,
                detail: activeRecipeTitle,
                swatch: (result.previewR, result.previewG, result.previewB)
            )
            return result
        }
    }

    // MARK: - Support, Gravity & Drying

    public func setSupport(kind: SupportKindChoice, warmth: Float? = nil) {
        supportKind = kind
        let resolvedWarmth = min(max(warmth ?? kind.defaultWarmth, 0.0), 1.0)
        supportWarmth = resolvedWarmth
        engineBridge.setSupport(kind: kind, warmth: resolvedWarmth)
        markDocumentDirty()
        invalidateBrushPreviews()
    }

    public func setSupportWarmth(_ warmth: Float) {
        let clamped = min(max(warmth, 0.0), 1.0)
        supportWarmth = clamped
        engineBridge.setSupport(kind: supportKind, warmth: clamped)
        markDocumentDirty()
        invalidateBrushPreviews(debounceMilliseconds: 180)
    }

    public func setGravity(x: Float, y: Float) {
        let mag = hypot(x, y)
        let clampedX = mag > 1.0 ? x / mag : x
        let clampedY = mag > 1.0 ? y / mag : y
        gravityX = clampedX
        gravityY = clampedY
        engineBridge.setGravity(x: clampedX, y: clampedY)
    }

    public func resetGravity() { setGravity(x: 0.0, y: 0.0) }

    public func setGravityTiltFraction(_ fraction: Float) {
        let clamped = fraction.isFinite ? min(max(fraction, 0.0), 1.0) : 0.0
        if clamped < 0.04 {
            resetGravity()
            return
        }
        let currentMag = hypot(gravityX, gravityY)
        let dirX: Float = currentMag >= 0.04 ? gravityX / currentMag : 0.0
        let dirY: Float = currentMag >= 0.04 ? gravityY / currentMag : 1.0
        setGravity(x: dirX * clamped, y: dirY * clamped)
    }

    public func commitPaperHumidity(_ amount: Float) {
        let clamped = amount.isFinite ? min(max(amount, 0.0), 1.0) : 0.0
        if clamped >= 0.05 {
            wetEntireSupport(amount: clamped)
        } else {
            _ = dryInstantly()
        }
    }

    public func wetEntireSupport(amount: Float = 0.65) {
        let clamped = amount.isFinite ? min(max(amount, 0.0), 1.0) : 0.65
        paperHumidity = clamped
        engineBridge.wetEntireSupport(amount: clamped)
        markDocumentDirty()
        refreshLayersFromEngine()
    }

    /// Wet tiles above which instant drying runs off `@MainActor` (≈0,6 ms of GPU work per wet
    /// tile on Apple Silicon: 48 tiles stay under ~30 ms and are dried synchronously).
    public static let synchronousDryWetTileLimit: UInt32 = 48

    @discardableResult
    public func dryInstantly() -> Bool {
        if engineBridge.isPerformingBackgroundIO || documentController.isFileOperationInProgress {
            let busy = EngineError.operationAlreadyInProgress()
            showToast(
                message: StudioL10n.string("No se pudo secar la capa"),
                detail: busy.userFacingDiagnosticDetail
            )
            return false
        }
        let wetTiles = engineBridge.pollTelemetry().activeTiles
        guard wetTiles > Self.synchronousDryWetTileLimit else {
            if engineBridge.isAttached {
                guard engineBridge.dryInstantly() else {
                    let detail = engineBridge.lastError?.userFacingDiagnosticDetail
                        ?? EngineError.operationAlreadyInProgress().userFacingDiagnosticDetail
                    showToast(
                        message: StudioL10n.string("No se pudo secar la capa"),
                        detail: detail
                    )
                    return false
                }
            }
            paperHumidity = 0.0
            markDocumentDirty()
            finishDryInstantly()
            return true
        }
        Task { @MainActor [weak self] in
            await self?.dryInstantlyInBackground()
        }
        return true
    }

    /// Dries the active layer off `@MainActor` behind the progress pill (canvas input paused).
    @discardableResult
    public func dryInstantlyInBackground() async -> Result<Void, EngineError> {
        let result = await documentController.performExclusiveEngineOperation(kind: .drying) {
            await engineBridge.dryInstantlyAsync()
        }
        switch result {
        case .success:
            paperHumidity = 0.0
            markDocumentDirty()
            finishDryInstantly()
        case .failure(let error):
            refreshLayersFromEngine()
            showToast(message: StudioL10n.string("No se pudo secar la capa"), detail: error.localizedDescription)
        }
        return result
    }

    private func finishDryInstantly() {
        refreshLayersFromEngine()
        showToast(message: StudioL10n.string("Secado físico completado"), detail: nil)
    }

    public func clearCanvas() {
        engineBridge.clearCanvas()
        markDocumentDirty()
        refreshLayersFromEngine()
    }

    // MARK: - Camera Navigation

    public func updateCamera(_ newCamera: ViewportCamera) {
        camera = newCamera
        engineBridge.setViewport(newCamera)
        onBrushVisualChanged?()
    }

    public func updateViewportSafeInsets(_ insets: ViewportSafeInsetsModel) {
        let clean = insets.sanitized
        guard camera.safeInsets != clean else { return }
        camera.safeInsets = clean
        engineBridge.setViewportSafeInsets(clean)
        onBrushVisualChanged?()
    }

    public func resetRotation() {
        var next = camera
        next.rotationRad = 0.0
        updateCamera(next)
    }

    public func resetCamera() {
        var next = camera
        next.reset()
        updateCamera(next)
    }

    public func zoomIn(factor: Float = 1.25) {
        guard factor.isFinite, factor > 0 else { return }
        var next = camera
        next.zoom = min(max(next.zoom * factor, ViewportCamera.minZoom), ViewportCamera.maxZoom)
        updateCamera(next)
    }

    public func zoomOut(factor: Float = 1.25) {
        guard factor.isFinite, factor > 0 else { return }
        var next = camera
        next.zoom = min(max(next.zoom / factor, ViewportCamera.minZoom), ViewportCamera.maxZoom)
        updateCamera(next)
    }

    public func zoomToActualSize() {
        let viewSize = viewportViewSize.width > 0 && viewportViewSize.height > 0
            ? viewportViewSize
            : CGSize(width: 1440, height: 900)
        let fit = camera.fitScale(viewSize: viewSize, canvasSize: activeCanvasSize)
        let targetZoom = Float(1.0 / max(fit, 0.05))
        var next = camera
        next.zoom = min(max(targetZoom, ViewportCamera.minZoom), ViewportCamera.maxZoom)
        updateCamera(next)
    }

    public func setZoomPreset(_ zoom: Float) {
        camera.zoom = min(max(zoom, ViewportCamera.minZoom), ViewportCamera.maxZoom)
        engineBridge.setViewport(camera)
    }

    public func rotateBy(degrees: Double) {
        guard degrees.isFinite else { return }
        var next = camera
        let deltaRad = Float(degrees * .pi / 180.0)
        var rotated = ViewportCamera.normalizedAngle(next.rotationRad + deltaRad)
        if abs(rotated) < (0.8 * Float.pi / 180.0) {
            rotated = 0.0
        }
        next.rotationRad = rotated
        updateCamera(next)
    }

    public func toggleFlipX() {
        var next = camera
        next.flipX.toggle()
        updateCamera(next)
    }

    // MARK: - Layers Management & Undo / Redo

    public func refreshLayersFromEngine() {
        guard engineBridge.isAttached else { return }
        let count = Int(engineBridge.layerCount())
        let active = Int(engineBridge.activeLayerIndex())
        var list: [LayerItem] = []
        list.reserveCapacity(count)
        for idx in 0..<count {
            if let item = engineBridge.layerInfo(at: UInt32(idx)) {
                list.append(item)
            }
        }
        if list != layers {
            layers = list
        }
        activeLayerIndex = min(active, max(list.count - 1, 0))
    }

    public func addLayer() {
        let nextNumber = layers.count + 1
        let created = engineBridge.addLayer(name: StudioL10n.string("Capa \(nextNumber)"))
        if created != UInt32.max {
            markDocumentDirty()
        }
        refreshLayersFromEngine()
    }

    public func selectLayer(at index: Int) {
        if engineBridge.selectLayer(at: UInt32(index)) {
            refreshLayersFromEngine()
        }
    }

    public func duplicateLayer(at index: Int) {
        if engineBridge.duplicateLayer(at: UInt32(index)) >= 0 {
            markDocumentDirty()
            refreshLayersFromEngine()
        }
    }

    public func deleteLayer(at index: Int) {
        guard layers.count > 1 else { return }
        if engineBridge.deleteLayer(at: UInt32(index)) {
            markDocumentDirty()
            refreshLayersFromEngine()
        }
    }

    public func moveLayer(from: Int, to: Int) {
        guard from != to, to >= 0, to < layers.count else { return }
        if engineBridge.moveLayer(from: UInt32(from), to: UInt32(to)) {
            markDocumentDirty()
            refreshLayersFromEngine()
        }
    }

    public func setLayerVisibility(at index: Int, visible: Bool) {
        engineBridge.setLayerVisibility(at: UInt32(index), visible: visible)
        markDocumentDirty()
        refreshLayersFromEngine()
    }

    public func setLayerOpacity(at index: Int, opacity: Float) {
        engineBridge.setLayerOpacity(at: UInt32(index), opacity: opacity)
        if index < layers.count {
            layers[index].opacity = opacity
        }
        markDocumentDirty()
    }

    public func setLayerLocked(at index: Int, locked: Bool) {
        engineBridge.setLayerLocked(at: UInt32(index), locked: locked)
        markDocumentDirty()
        refreshLayersFromEngine()
    }

    public func renameLayer(at index: Int, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        engineBridge.renameLayer(at: UInt32(index), name: trimmed)
        markDocumentDirty()
        refreshLayersFromEngine()
    }

    public func setLayerBlendMode(at index: Int, mode: LayerBlendModeChoice) {
        guard index >= 0 && index < layers.count else { return }
        guard engineBridge.setLayerBlendMode(at: UInt32(index), mode: mode) else { return }
        layers[index].blendMode = mode
        markDocumentDirty()
        refreshLayersFromEngine()
        showToast(message: StudioL10n.string("Modo de capa"), detail: mode.label)
    }

    public func mergeLayerDown(at index: Int) {
        guard index > 0 else { return }
        Task { @MainActor [weak self] in
            await self?.mergeLayerDownInBackground(at: index)
        }
    }

    /// Merges a layer down off `@MainActor`: the engine first dries the layer, which takes
    /// seconds on a wet 4K sheet.
    @discardableResult
    public func mergeLayerDownInBackground(at index: Int) async -> Result<Void, EngineError> {
        guard index > 0 else { return .failure(.operationAlreadyInProgress()) }
        let result = await documentController.performExclusiveEngineOperation(kind: .mergingLayers) {
            await engineBridge.mergeLayerDownAsync(at: UInt32(index))
        }
        refreshLayersFromEngine()
        switch result {
        case .success:
            markDocumentDirty()
            showToast(message: StudioL10n.string("Capa fusionada hacia abajo"), detail: nil)
        case .failure(let error):
            showToast(message: StudioL10n.string("No se pudo fusionar la capa"), detail: error.localizedDescription)
        }
        return result
    }

    public func duplicateActiveLayer() { duplicateLayer(at: activeLayerIndex) }
    public func deleteActiveLayer() { deleteLayer(at: activeLayerIndex) }
    public func mergeActiveLayerDown() { mergeLayerDown(at: activeLayerIndex) }
    public func moveActiveLayer(delta: Int) { moveLayer(from: activeLayerIndex, to: activeLayerIndex + delta) }

    public func toggleActiveLayerVisibility() {
        guard let current = activeLayer else { return }
        setLayerVisibility(at: current.index, visible: !current.visible)
    }

    public func toggleActiveLayerLock() {
        guard let current = activeLayer else { return }
        setLayerLocked(at: current.index, locked: !current.locked)
    }

    public func undo() {
        if engineBridge.undo() {
            regionSelection.historyDidChange(isUndo: true)
            markDocumentDirty()
            refreshLayersFromEngine()
            markMixingTrayDirty()
            refreshMixingTrayImage()
            showToast(message: StudioL10n.string("Deshecho"), detail: nil)
        }
    }

    public func redo() {
        if engineBridge.redo() {
            regionSelection.historyDidChange(isUndo: false)
            markDocumentDirty()
            refreshLayersFromEngine()
            markMixingTrayDirty()
            refreshMixingTrayImage()
            showToast(message: StudioL10n.string("Rehecho"), detail: nil)
        }
    }

    // MARK: - Document Coordination

    @discardableResult
    public func confirmCanvasPresetChange(to requested: CanvasPresetChoice) -> Bool {
        documentController.cancelPendingCanvasPresetChange()
        guard requested != canvasPreset else { return false }
        return createNewDocument(preset: requested, support: supportKind, warmth: supportWarmth)
    }

    @discardableResult
    public func confirmPendingCanvasPresetChange() -> Bool {
        guard let requested = pendingCanvasPresetChange else { return false }
        return confirmCanvasPresetChange(to: requested)
    }

    public func refreshCustomPigmentsFromEngine() {
        guard engineBridge.isAttached, !engineBridge.isPerformingBackgroundIO else { return }
        let synced = engineBridge.customPigments()
        if synced != customPigments {
            customPigments = synced
        }
    }

    func syncDocumentStateAfterLoad() {
        endSelection()
        let t = engineBridge.pollTelemetry()
        latestTelemetry = t
        telemetry = t
        if t.canvasWidth > 0 && t.canvasHeight > 0 {
            let nextSize = CGSize(width: CGFloat(t.canvasWidth), height: CGFloat(t.canvasHeight))
            if cachedCanvasSize != nextSize {
                cachedCanvasSize = nextSize
            }
        }
        if let matched = CanvasPresetChoice.matchingDimensions(width: t.canvasWidth, height: t.canvasHeight) {
            documentController.setCanvasPresetFromEngineSync(matched)
        }
        supportKind = engineBridge.supportKind()
        supportWarmth = engineBridge.supportWarmth()
        refreshCustomPigmentsFromEngine()
        let recipe = engineBridge.activePigmentRecipe()
        activeRecipe = recipe
        activeNamedRecipeTitle = nil
        brushWater = recipe.water
        brushLoad = recipe.load
        hasCustomSampledSwatch = false
        resetCamera()
        refreshLayersFromEngine()
        markMixingTrayDirty()
        refreshMixingTrayImage()
        invalidateBrushPreviews()
        onBrushVisualChanged?()
    }

    @discardableResult
    public func createNewDocument(preset: CanvasPresetChoice, support: SupportKindChoice, warmth: Float) -> Bool {
        let resolvedPreset: CanvasPresetChoice
        if case .custom(let width, let height) = preset {
            guard let snapped = EngineBridge.validateCustomCanvasDimensions(width: width, height: height) else {
                let error = EngineError(
                    status: .invalidArgument,
                    diagnosticMessage: StudioL10n.string(
                        "Dimensiones de pliego personalizadas no válidas (\(width)×\(height) px · máximo 4096 teselas de 64 px)."
                    )
                )
                documentController.reportError(error, context: .engineHealth)
                return false
            }
            resolvedPreset = .custom(width: snapped.width, height: snapped.height)
        } else {
            resolvedPreset = preset
        }

        if engineBridge.isAttached {
            guard engineBridge.newDocument(preset: resolvedPreset, support: support, warmth: warmth) else {
                let error = engineBridge.lastError
                    ?? engineBridge.captureLastError(fallbackStatus: .invalidArgument)
                documentController.reportError(error, context: .engineHealth)
                return false
            }
        }

        customPigments.removeAll()
        supportKind = support
        supportWarmth = warmth
        documentController.completeNewDocumentCreation(preset: resolvedPreset)
        cachedCanvasSize = resolvedPreset.pixelSize
        resetCamera()
        refreshLayersFromEngine()
        markMixingTrayDirty()
        refreshMixingTrayImage()
        invalidateBrushPreviews()
        onBrushVisualChanged?()
        showToast(
            message: StudioL10n.string("Nuevo pliego listo"),
            detail: "\(resolvedPreset.label) · \(support.label)"
        )
        return true
    }

    // MARK: - Telemetry & Engine Configuration Sync

    private func refreshTelemetrySoon() {
        if engineBridge.isAttached {
            handlePolledTelemetry(engineBridge.pollTelemetry())
        }
    }

    public func handlePolledTelemetry(_ snapshot: TelemetrySnapshot) {
        latestTelemetry = snapshot

        if snapshot.canvasWidth > 0 && snapshot.canvasHeight > 0 {
            let nextCanvasSize = CGSize(
                width: CGFloat(snapshot.canvasWidth),
                height: CGFloat(snapshot.canvasHeight)
            )
            if cachedCanvasSize != nextCanvasSize {
                cachedCanvasSize = nextCanvasSize
            }
        }

        let layerMetaChanged = snapshot.layerCount != telemetryLayerCount
            || snapshot.activeLayerIndex != telemetry.activeLayerIndex
            || snapshot.wetStatus != wetStatus

        if canUndo != snapshot.canUndo { canUndo = snapshot.canUndo }
        if canRedo != snapshot.canRedo { canRedo = snapshot.canRedo }
        if wetStatus != snapshot.wetStatus { wetStatus = snapshot.wetStatus }
        if telemetryLayerCount != snapshot.layerCount { telemetryLayerCount = snapshot.layerCount }
        if abs(telemetryActiveRecipeR - snapshot.activeRecipeR) > 1e-4 {
            telemetryActiveRecipeR = snapshot.activeRecipeR
        }
        if abs(telemetryActiveRecipeG - snapshot.activeRecipeG) > 1e-4 {
            telemetryActiveRecipeG = snapshot.activeRecipeG
        }
        if abs(telemetryActiveRecipeB - snapshot.activeRecipeB) > 1e-4 {
            telemetryActiveRecipeB = snapshot.activeRecipeB
        }

        // When the Telemetry HUD is hidden, ignore tiny `<0.01` brush reservoir fluctuations so
        // `@Observable` `telemetry` doesn't invalidate SwiftUI readers at 30 Hz during strokes
        // (`CanvasNSView` reads `latestTelemetry` directly for smooth cursor arcs).
        let reservoirThreshold: Float = showTelemetryHUD ? 0.002 : 0.01
        let functionalTelemetryChanged = layerMetaChanged
            || snapshot.canUndo != telemetry.canUndo
            || snapshot.canRedo != telemetry.canRedo
            || snapshot.undoSteps != telemetry.undoSteps
            || snapshot.redoSteps != telemetry.redoSteps
            || snapshot.canvasWidth != telemetry.canvasWidth
            || snapshot.canvasHeight != telemetry.canvasHeight
            || abs(snapshot.brushWaterRemaining - telemetry.brushWaterRemaining) > reservoirThreshold
            || abs(snapshot.brushPigmentRemaining - telemetry.brushPigmentRemaining) > reservoirThreshold
            || abs(snapshot.activeRecipeR - telemetry.activeRecipeR) > 1e-4
            || abs(snapshot.activeRecipeG - telemetry.activeRecipeG) > 1e-4
            || abs(snapshot.activeRecipeB - telemetry.activeRecipeB) > 1e-4

        if (showTelemetryHUD && snapshot != telemetry) || functionalTelemetryChanged {
            telemetry = snapshot
        }
        if layerMetaChanged || layers.isEmpty {
            refreshLayersFromEngine()
        }
    }

    public func syncEngineConfiguration() {
        engineBridge.setStudioTheme(studioTheme)
        engineBridge.setSupport(kind: supportKind, warmth: supportWarmth)
        for slot in customPigments.keys.sorted() {
            if let custom = customPigments[slot] {
                _ = engineBridge.setCustomPigment(
                    slot: UInt32(slot),
                    r: custom.previewR,
                    g: custom.previewG,
                    b: custom.previewB,
                    opacity: custom.customOpacity ?? .semiOpaque,
                    name: custom.name
                )
            }
        }
        engineBridge.setPigmentRecipe(activeRecipe)
        brushSettings.syncToEngine()
        engineBridge.setGravity(x: gravityX, y: gravityY)
        engineBridge.setSymmetry(drawingAids.symmetry)
        engineBridge.setDryingPaused(dryingPaused)
        engineBridge.setDryingSpeed(dryingSpeed)
        engineBridge.setRenderMode(moistureMap: renderMoistureMap)
        engineBridge.setViewportSafeInsets(camera.safeInsets)
        engineBridge.setViewport(camera)
        refreshLayersFromEngine()
        markMixingTrayDirty()
        refreshMixingTrayImage()
        onThemeChanged?(studioTheme)
    }
}
