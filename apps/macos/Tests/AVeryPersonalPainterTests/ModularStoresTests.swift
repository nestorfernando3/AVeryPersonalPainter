import CoreGraphics
import Foundation
import Testing
@testable import AVeryPersonalPainterCore

@Suite("Modularized StudioState Sub-Models: BrushSettingsStore, DocumentController, ReferenceImageModel, ChromeState")
@MainActor
struct ModularStoresTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "org.averypersonalpainter.tests.modular.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    // MARK: - BrushSettingsStore

    @Test("Saved brushes restore their tool and settings, survive a relaunch, and can be replaced or deleted")
    func customBrushes() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let bridge = EngineBridge()
        let store = BrushSettingsStore(engineBridge: bridge, userDefaults: defaults)
        store.selectTool(.watercolorFlat)
        store.brushSize = 61
        store.brushWater = 0.3
        store.brushDynamics.jitter = 0.4
        let dynamics = store.brushDynamics
        #expect(store.saveCurrentBrush(named: "   ") == nil)
        let saved = try #require(store.saveCurrentBrush(named: " Cielo "))
        #expect(saved.name == "Cielo")

        store.brushSize = 20
        store.selectTool(.graphite2B)
        let reloaded = BrushSettingsStore(engineBridge: bridge, userDefaults: defaults)
        #expect(reloaded.customBrushes == [saved])
        reloaded.applyCustomBrush(saved)
        #expect(reloaded.selectedTool == .watercolorFlat)
        #expect(reloaded.brushSize == 61)
        #expect(abs(reloaded.brushWater - 0.3) < 1e-6)
        #expect(reloaded.brushDynamics == dynamics)

        reloaded.brushSize = 90
        #expect(reloaded.saveCurrentBrush(named: "cielo")?.id == saved.id)
        #expect(reloaded.customBrushes.map(\.settings.size) == [90])
        reloaded.deleteCustomBrush(id: saved.id)
        #expect(BrushSettingsStore(engineBridge: bridge, userDefaults: defaults).customBrushes.isEmpty)
    }

    @Test("BrushSettingsStore isolates per-tool memory, dynamics, pressure spline, favorites, and debounced persistence")
    func brushSettingsStoreBehaviorAndPersistence() async throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bridge = EngineBridge()
        let store = BrushSettingsStore(
            engineBridge: bridge,
            userDefaults: defaults,
            toolMemoryDebounceInterval: .milliseconds(25)
        )

        store.selectTool(.watercolorFlat)
        store.brushSize = 72.0
        store.brushWater = 0.84
        store.brushLoad = 0.62
        store.brushDynamics = BrushDynamicsModel(
            opacity: 0.78,
            flow: 0.68,
            granulationBoost: 0.45,
            spacingScale: 1.15,
            jitter: 0.12
        )
        #expect(store.isToolModifiedFromDefault(.watercolorFlat))

        store.selectTool(.graphite6B)
        #expect(abs(store.brushSize - ToolChoice.graphite6B.defaultSize) < 1e-4)
        store.brushSize = 16.0

        store.selectTool(.watercolorFlat)
        #expect(abs(store.brushSize - 72.0) < 1e-4)
        #expect(abs(store.brushWater - 0.84) < 1e-4)
        #expect(abs(store.brushLoad - 0.62) < 1e-4)
        #expect(abs(store.brushDynamics.granulationBoost - 0.45) < 1e-4)

        // Pressure spline & favorite persistence
        store.applyPressurePreset(.soft)
        #expect(store.pressurePreset == .soft)
        #expect(store.pressureSpline == PressureSplineState.fromPreset(.soft, deadzone: store.pressureSpline.deadzone))
        store.toggleFavoriteTool(.willowCharcoal)
        store.toggleFavoriteTool(.dipPenInk)
        #expect(store.favoriteTools.count == BrushSettingsStore.maxFavoriteTools)
        #expect(store.isFavoriteTool(.dipPenInk))

        // Wait (bounded) for debounced save and reload a fresh store without flaky fixed-sleep races.
        let deadline = ContinuousClock().now + .seconds(10)
        while defaults.data(forKey: BrushSettingsStore.toolMemoriesDefaultsKey) == nil,
              ContinuousClock().now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(defaults.data(forKey: BrushSettingsStore.toolMemoriesDefaultsKey) != nil)
        let reloaded = BrushSettingsStore(engineBridge: bridge, userDefaults: defaults)
        reloaded.selectTool(.watercolorFlat)
        #expect(abs(reloaded.brushSize - 72.0) < 1e-4)
        #expect(abs(reloaded.brushWater - 0.84) < 1e-4)
        #expect(abs(reloaded.brushLoad - 0.62) < 1e-4)
        #expect(abs(reloaded.brushDynamics.granulationBoost - 0.45) < 1e-4)
        #expect(reloaded.isFavoriteTool(.dipPenInk))

        // Reset current tool restores defaults cleanly
        reloaded.resetActiveToolToDefaults()
        #expect(!reloaded.isToolModifiedFromDefault(.watercolorFlat))
        #expect(abs(reloaded.brushSize - ToolChoice.watercolorFlat.defaultSize) < 1e-4)
    }

    // MARK: - DocumentController (Non-Blocking Progress & Structured Recovery Alerts)

    @Test("DocumentController exposes activeFileOperation during async save and clears it on completion")
    func documentControllerAsyncSaveProgressLifecycle() async {
        let (defaults, suiteName) = makeDefaults()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-doc-ctrl-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let targetURL = tempDir.appendingPathComponent("estudio-marino.avpp")
        var observedDuringIO: FileOperationProgress?

        let recents = RecentDocumentsStore(
            defaults: defaults,
            storageKey: "test.docctrl.recents",
            requireExistingFiles: false
        )
        let autosave = AutosaveManager(recoveryDirectory: tempDir)

        var controllerBox: DocumentController?
        let handlers = DocumentFileIOHandlers(
            saveAsync: { _ in
                observedDuringIO = controllerBox?.activeFileOperation
                try? await Task.sleep(for: .milliseconds(25))
                return .success(())
            },
            loadAsync: { _ in .success(()) },
            exportAsync: { _, _ in .success(()) },
            autosaveAsync: { _ in .success(()) },
            saveSync: { _ in .success(()) },
            loadSync: { _ in .success(()) },
            exportSync: { _, _ in .success(()) },
            autosaveSync: { _ in true }
        )

        let controller = DocumentController(
            engineBridge: EngineBridge(),
            userDefaults: defaults,
            recentDocumentsStore: recents,
            autosaveManager: autosave,
            ioHandlers: handlers,
            systemRecentDocumentRecorder: { _ in }
        )
        controllerBox = controller
        controller.markDocumentDirty()
        #expect(controller.hasUnsavedChanges)
        #expect(controller.activeFileOperation == nil)

        let result = await controller.saveDocumentAsync(to: targetURL)
        if case .failure(let err) = result {
            Issue.record("Expected saveDocumentAsync to succeed, got \(err)")
        }

        #expect(observedDuringIO?.kind == .saving)
        #expect(observedDuringIO?.documentName == "estudio-marino.avpp")
        #expect(controller.activeFileOperation == nil)
        #expect(controller.currentDocumentURL == targetURL)
        #expect(!controller.hasUnsavedChanges)
        #expect(controller.pendingErrorAlert == nil)
        #expect(controller.recentDocumentURLs.first == targetURL.standardizedFileURL)
    }

    @Test("DocumentController surfaces real Rust failure reason and tailored recovery actions on save/open/device-lost errors")
    func documentControllerStructuredErrorAlertsAndRecoveryActions() async throws {
        let (defaults, suiteName) = makeDefaults()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-doc-err-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let saveError = EngineError(
            status: .ioError,
            diagnosticMessage: "Disk full while writing archive entry canvas.bin"
        )
        let deviceLostError = EngineError(
            status: .gpuError,
            diagnosticMessage: "wgpu queue submit failed: device lost",
            gpuDiagnosticMessage: "MTLDeviceRemoved",
            isPoisoned: false,
            isDeviceLost: true
        )
        let corruptOpenError = EngineError(
            status: .corruptDocument,
            diagnosticMessage: "Invalid .avpp magic header at byte 0"
        )

        let handlers = DocumentFileIOHandlers(
            saveAsync: { _ in .failure(saveError) },
            loadAsync: { _ in .failure(corruptOpenError) },
            exportAsync: { _, _ in .failure(deviceLostError) },
            autosaveAsync: { _ in .failure(saveError) },
            saveSync: { _ in .failure(saveError) },
            loadSync: { _ in .failure(corruptOpenError) },
            exportSync: { _, _ in .failure(deviceLostError) },
            autosaveSync: { _ in false }
        )

        let controller = DocumentController(
            engineBridge: EngineBridge(),
            userDefaults: defaults,
            recentDocumentsStore: RecentDocumentsStore(
                defaults: defaults,
                storageKey: "test.docerr.recents",
                requireExistingFiles: false
            ),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir),
            ioHandlers: handlers,
            systemRecentDocumentRecorder: { _ in }
        )

        // 1. Save I/O failure -> real Rust diagnostic + [.saveAs, .retry, .cancel]
        let saveURL = tempDir.appendingPathComponent("obra-fallo.avpp")
        let saveOutcome = await controller.saveDocumentAsync(to: saveURL)
        if case .success = saveOutcome {
            Issue.record("Expected saveDocumentAsync failure")
        }
        let saveAlert = try #require(controller.pendingErrorAlert)
        #expect(saveAlert.title == StudioL10n.string("No se pudo guardar «\(saveURL.lastPathComponent)»"))
        #expect(saveAlert.informativeText.contains("Disk full while writing archive entry canvas.bin"))
        #expect(saveAlert.actions == [.saveAs, .retry, .cancel])
        #expect(controller.activeFileOperation == nil)

        // 2. Corrupt open failure -> real diagnostic + [.retry, .openAnother, .cancel]
        controller.dismissErrorAlert()
        #expect(controller.pendingErrorAlert == nil)
        let openURL = tempDir.appendingPathComponent("corrupto.avpp")
        _ = await controller.loadDocumentAsync(from: openURL)
        #expect(controller.pendingErrorAlert?.informativeText.contains("Invalid .avpp magic header") == true)
        #expect(controller.pendingErrorAlert?.actions == [.retry, .openAnother, .cancel])

        // 3. GPU device-lost failure during export -> offers [.recreateEngine, .cancel]
        let exportURL = tempDir.appendingPathComponent("salida.png")
        _ = await controller.exportImageAsync(to: exportURL, format: .png16DisplayP3)
        #expect(controller.pendingErrorAlert?.error.isDeviceLost == true)
        #expect(controller.pendingErrorAlert?.informativeText.contains("MTLDeviceRemoved") == true)
        #expect(controller.pendingErrorAlert?.actions == [.recreateEngine, .cancel])

        // 4. Staging canvas preset change works independently
        controller.requestCanvasPresetChange(.a4Landscape)
        #expect(controller.pendingCanvasPresetChange == .a4Landscape)
        controller.cancelPendingCanvasPresetChange()
        #expect(controller.pendingCanvasPresetChange == nil)
    }

    // MARK: - ReferenceImageModel

    @Test("ReferenceImageModel clamps opacity/zoom/pan and matches Display P3 colors via Beer-Lambert solver")
    func referenceImageModelClampingAndSampling() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let refModel = ReferenceImageModel(userDefaults: defaults)

        // Opacity & zoom clamping
        refModel.referenceOpacity = 5.0
        #expect(refModel.referenceOpacity == 1.0)
        refModel.referenceOpacity = 0.01
        #expect(refModel.referenceOpacity == 0.15)
        refModel.referenceOpacity = .nan
        #expect(refModel.referenceOpacity == 1.0)

        refModel.referenceZoom = 12.0
        #expect(refModel.referenceZoom == 4.0)
        refModel.referenceZoom = 0.2
        #expect(refModel.referenceZoom == 1.0)

        // Grayscale toggle syncs with tone mode
        refModel.referenceGrayscale = true
        #expect(refModel.referenceToneMode == .grayscale)
        refModel.referenceToneMode = .posterize3
        #expect(refModel.referenceGrayscale == true)
        refModel.referenceGrayscale = false
        #expect(refModel.referenceToneMode == .original)

        // Pan clamping at 2x zoom keeps at least 25% of the zoomed image inside the viewport:
        // scaled = 600, minVisible = 150, maxOffset = (340 + 600) * 0.5 - 150 = 320
        let clamped = ReferenceImageModel.clampedReferencePanOffset(
            CGSize(width: 900, height: -900),
            fittedSize: CGSize(width: 300, height: 300),
            zoom: 2.0,
            viewportSize: CGSize(width: 340, height: 340)
        )
        #expect(abs(clamped.width - 320.0) < 1e-4)
        #expect(abs(clamped.height + 320.0) < 1e-4)

        // 5x5 sampling bitmap returns exact constant color
        let solidBlue = Array(repeating: [UInt8(36), UInt8(76), UInt8(184), UInt8(255)], count: 16 * 16).flatMap { $0 }
        let bitmap = ReferenceSamplingBitmap(width: 16, height: 16, rgba8: solidBlue)
        let sampled = bitmap?.sampleAverage5x5DisplayP3(normalizedX: 0.5, normalizedY: 0.5)
        #expect(sampled != nil)
        if let sampled {
            #expect(abs(sampled.r - Float(36.0 / 255.0)) < 0.02)
            #expect(abs(sampled.g - Float(76.0 / 255.0)) < 0.02)
            #expect(abs(sampled.b - Float(184.0 / 255.0)) < 0.02)
        }
    }

    // MARK: - ChromeState

    @Test("ChromeState manages popovers, radial menu geometry, Escape priority stack, and preference persistence")
    func chromeStateOverlaysAndEscapeStack() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let chrome = ChromeState(userDefaults: defaults)
        #expect(!chrome.showTelemetryHUD)
        #expect(chrome.studioTheme == .lightStone)
        #expect(chrome.handedness == .rightHanded)

        chrome.studioTheme = .darkNeutral
        chrome.handedness = .leftHanded
        chrome.showTelemetryHUD = true

        let reloaded = ChromeState(userDefaults: defaults)
        #expect(reloaded.studioTheme == .darkNeutral)
        #expect(reloaded.handedness == .leftHanded)
        #expect(reloaded.showTelemetryHUD == true)

        // Mutual exclusivity between Brush Gallery & Physical Palette
        chrome.toggleBrushGallery(selectedToolCategory: .watercolor)
        #expect(chrome.isBrushGalleryOpen)
        chrome.togglePalette()
        #expect(chrome.isPaletteOpen)
        #expect(!chrome.isBrushGalleryOpen)

        // Single palette: a pinned palette behind the gallery counts as folded, so the kidney keeps its
        // pigments, and P brings it back instead of closing it out of sight.
        #expect(chrome.isPaletteUnfolded)
        chrome.isPalettePinned = true
        chrome.toggleBrushGallery(selectedToolCategory: .watercolor)
        #expect(chrome.isPaletteOpen)
        #expect(!chrome.isPaletteUnfolded)
        chrome.togglePalette()
        #expect(chrome.isPaletteUnfolded)
        #expect(!chrome.isBrushGalleryOpen)
        chrome.handleCanvasTouchDown()
        #expect(chrome.isPaletteUnfolded)
        chrome.isPalettePinned = false

        // Open radial menu near edge -> origin clamps inside container
        chrome.openRadialMenu(at: CGPoint(x: 10, y: 10), in: CGSize(width: 800, height: 600))
        #expect(chrome.radialMenu.isOpen)
        #expect(chrome.radialMenu.centerYDown.x > 100)
        #expect(chrome.radialMenu.centerYDown.y > 100)

        // Escape stack dismisses in strict priority order: radialMenu -> brushDynamics -> palette
        chrome.isBrushDynamicsPopoverOpen = true
        #expect(chrome.dismissActiveOverlayOnEscape() == true)
        #expect(!chrome.radialMenu.isOpen)
        #expect(chrome.isBrushDynamicsPopoverOpen)
        #expect(chrome.isPaletteOpen)

        #expect(chrome.dismissActiveOverlayOnEscape() == true)
        #expect(!chrome.isBrushDynamicsPopoverOpen)
        #expect(chrome.isPaletteOpen)

        #expect(chrome.dismissActiveOverlayOnEscape() == true)
        #expect(!chrome.isPaletteOpen)

        // First-launch welcome card is the last overlay Escape closes, and stays dismissed.
        #expect(chrome.isWelcomeVisible)
        #expect(chrome.dismissActiveOverlayOnEscape() == true)
        #expect(!chrome.isWelcomeVisible)
        #expect(chrome.dismissActiveOverlayOnEscape() == false)

        // Focus mode toggles cleanly
        chrome.toggleFocusMode()
        #expect(chrome.isFocusMode)
        chrome.toggleFocusMode()
        #expect(!chrome.isFocusMode)

        // Toast announcement
        chrome.showToast(message: "Test", detail: "Detail")
        #expect(chrome.toast?.message == "Test")
        #expect(chrome.toast?.detail == "Detail")
    }
}
