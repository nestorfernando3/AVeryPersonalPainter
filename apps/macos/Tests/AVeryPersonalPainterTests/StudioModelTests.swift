import Foundation
import Testing
@testable import AVeryPersonalPainterCore

@Suite("StudioModel Memory, Dirty State, Pressure Spline & Autosave")
@MainActor
struct StudioModelTests {
    private func makeIsolatedModel(
        toolMemoryDebounceInterval: Duration = .milliseconds(275),
        systemRecentDocumentRecorder: (@MainActor (URL) -> Void)? = { _ in }
    ) -> (StudioModel, UserDefaults, String, URL) {
        let suiteName = "org.averypersonalpainter.tests.model.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-autosave-test-\(UUID().uuidString)", isDirectory: true)
        let recents = RecentDocumentsStore(
            defaults: defaults,
            storageKey: "test.model.recents",
            requireExistingFiles: false
        )
        let autosave = AutosaveManager(recoveryDirectory: tempDir)
        let model = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: recents,
            autosaveManager: autosave,
            toolMemoryDebounceInterval: toolMemoryDebounceInterval,
            systemRecentDocumentRecorder: systemRecentDocumentRecorder
        )
        return (model, defaults, suiteName, tempDir)
    }

    private func waitUntil(
        timeout: Duration = .seconds(10),
        pollInterval: Duration = .milliseconds(20),
        condition: @MainActor () -> Bool
    ) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            if clock.now >= deadline {
                return false
            }
            try await Task.sleep(for: pollInterval)
        }
        return true
    }

    @Test("Per-tool size, water, and load memory persists independently across watercolor and graphite tools")
    func perToolMemoryAcrossMedia() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Customize Watercolor Round
        model.selectTool(.watercolorRound)
        model.brushSize = 96.0
        model.brushWater = 0.88
        model.brushLoad = 0.42

        // Switch to Graphite 2B -> gets Graphite defaults, then customize
        model.selectTool(.graphite2B)
        #expect(abs(model.brushSize - ToolChoice.graphite2B.defaultSize) < 1e-4)
        #expect(abs(model.brushWater - ToolChoice.graphite2B.defaultWater) < 1e-4)
        #expect(abs(model.brushLoad - ToolChoice.graphite2B.defaultLoad) < 1e-4)
        model.brushSize = 24.0
        model.brushLoad = 0.61

        // Switch to Watercolor Mop -> customize
        model.selectTool(.watercolorMop)
        model.brushSize = 180.0
        model.brushWater = 0.95

        // Return to Watercolor Round -> exact remembered values restored
        model.selectTool(.watercolorRound)
        #expect(abs(model.brushSize - 96.0) < 1e-4)
        #expect(abs(model.brushWater - 0.88) < 1e-4)
        #expect(abs(model.brushLoad - 0.42) < 1e-4)

        // Return to Graphite 2B -> exact remembered values restored
        model.selectTool(.graphite2B)
        #expect(abs(model.brushSize - 24.0) < 1e-4)
        #expect(abs(model.brushLoad - 0.61) < 1e-4)

        // Clamping obeys each tool's [minSize, maxSize]
        model.brushSize = 999.0
        #expect(abs(model.brushSize - ToolChoice.graphite2B.maxSize) < 1e-4)
        model.brushSize = 0.1
        #expect(abs(model.brushSize - ToolChoice.graphite2B.minSize) < 1e-4)
    }

    @Test("Dirty state transitions and native window metadata callbacks fire accurately")
    func dirtyStateTransitionsAndWindowMetadata() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        var metadataEvents: [(String, Bool)] = []
        model.onWindowMetadataChanged = { title, isEdited in
            metadataEvents.append((title, isEdited))
        }

        #expect(!model.hasUnsavedChanges)
        #expect(model.documentDisplayTitle == StudioL10n.string("Obra sin título"))

        // Marking dirty notifies window metadata
        model.markDocumentDirty()
        #expect(model.hasUnsavedChanges)
        #expect(metadataEvents.last?.0 == StudioL10n.string("Obra sin título"))
        #expect(metadataEvents.last?.1 == true)

        // Creating a new sheet clears dirty flag and resets URL
        model.createNewDocument(preset: .a4Portrait, support: .rough, warmth: 0.45)
        #expect(!model.hasUnsavedChanges)
        #expect(model.canvasPreset == .a4Portrait)
        #expect(model.supportKind == .rough)
        #expect(model.currentDocumentURL == nil)
        #expect(metadataEvents.last?.1 == false)

        // Support swap marks dirty
        model.setSupport(kind: .warmCream)
        #expect(model.hasUnsavedChanges)

        // Clear dirty via new document, then verify clearCanvas / dry / wetAll / mixing tray mark dirty
        model.createNewDocument(preset: .preset2K, support: .coldPress, warmth: 0.35)
        #expect(!model.hasUnsavedChanges)
        model.wetEntireSupport()
        #expect(model.hasUnsavedChanges)

        model.createNewDocument(preset: .preset2K, support: .coldPress, warmth: 0.35)
        model.dryInstantly()
        #expect(model.hasUnsavedChanges)

        model.createNewDocument(preset: .preset2K, support: .coldPress, warmth: 0.35)
        model.clearCanvas()
        #expect(model.hasUnsavedChanges)

        model.createNewDocument(preset: .preset2K, support: .coldPress, warmth: 0.35)
        model.strokeMixingTray(x: 120, y: 120, prevX: 110, prevY: 110, pressure: 0.6, isStart: true)
        #expect(model.hasUnsavedChanges)
    }

    @Test("Pressure spline presets produce valid, monotone curves with Soft > Balanced > Firm at midpoint")
    func pressureSplinePresetsAndEvaluation() {
        let soft = PressureSplineState.fromPreset(.soft, deadzone: 0.02)
        let balanced = PressureSplineState.fromPreset(.balanced, deadzone: 0.02)
        let firm = PressureSplineState.fromPreset(.firm, deadzone: 0.02)

        #expect(soft == PressureSplineState(p1x: 0.25, p1y: 0.39, p2x: 0.65, p2y: 0.80, deadzone: 0.02))
        #expect(balanced == PressureSplineState(p1x: 0.33, p1y: 0.33, p2x: 0.66, p2y: 0.66, deadzone: 0.02))
        #expect(firm == PressureSplineState(p1x: 0.42, p1y: 0.22, p2x: 0.76, p2y: 0.60, deadzone: 0.02))

        for spline in [soft, balanced, firm] {
            // Deadzone yields 0
            #expect(spline.evaluate(at: 0.0) == 0.0)
            #expect(spline.evaluate(at: 0.02) == 0.0)
            // Full pressure yields 1
            #expect(abs(spline.evaluate(at: 1.0) - 1.0) < 1e-3)

            // Monotonicity across [0, 1]
            var prev: Float = 0.0
            for step in 0...50 {
                let raw = Float(step) / 50.0
                let out = spline.evaluate(at: raw)
                #expect(out >= prev - 1e-4)
                #expect(out >= 0.0 && out <= 1.0)
                prev = out
            }
        }

        // At midpoint 0.5: soft yields higher pressure than balanced, which yields higher than firm
        let midSoft = soft.evaluate(at: 0.5)
        let midBalanced = balanced.evaluate(at: 0.5)
        let midFirm = firm.evaluate(at: 0.5)
        #expect(midSoft > midBalanced + 0.05)
        #expect(midBalanced > midFirm + 0.05)
    }

    @Test("Finder cold-launch queue filters .avpp URLs and AutosaveManager performs atomic snapshot lifecycle")
    func finderQueueAndAutosaveLifecycle() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let doc1 = URL(fileURLWithPath: "/tmp/obra-uno.avpp")
        let doc2 = URL(fileURLWithPath: "/tmp/ignore-me.png")
        model.enqueueOpenDocumentURLs([doc1, doc2, doc1])
        #expect(model.pendingOpenDocumentURLs == [doc1.standardizedFileURL])

        // Autosave atomic write & clean removal
        #expect(!model.autosaveManager.hasRecoverySnapshot)
        let wrote = model.autosaveManager.writeRecoveryAtomically { path in
            let data = Data("avpp-recovery-payload".utf8)
            return FileManager.default.createFile(atPath: path, contents: data)
        }
        #expect(wrote)
        #expect(model.autosaveManager.hasRecoverySnapshot)
        #expect(model.autosaveManager.recoveryTimestamp != nil)

        model.prepareForCleanTermination()
        #expect(!model.autosaveManager.hasRecoverySnapshot)
        #expect(!model.isRecoveryBannerVisible)
    }

    @Test("All 20 curated studio instruments map cleanly across 4 categories with valid physical defaults")
    func all20BrushCatalogInvariants() {
        #expect(ToolChoice.allCases.count == 20)
        #expect(ToolCategoryChoice.allCases.count == 4)
        #expect(ToolChoice.watercolorTools.count == 10)
        #expect(ToolChoice.gouacheInkTools.count == 3)
        #expect(ToolChoice.dryMediaTools.count == 5)
        #expect(ToolChoice.maskingTools.count == 2)
        #expect(ToolChoice.favoriteStudioTools.count == 6)

        let combined = ToolChoice.watercolorTools + ToolChoice.gouacheInkTools + ToolChoice.dryMediaTools
            + ToolChoice.maskingTools
        #expect(combined.count == 20)
        #expect(Set(combined).count == 20)

        let rawValues = Set(ToolChoice.allCases.map(\.rawValue))
        #expect(rawValues == Set(0..<20))

        for tool in ToolChoice.allCases {
            #expect(tool.ffiValue == tool.rawValue)
            #expect(!tool.name.isEmpty)
            #expect(!tool.shortName.isEmpty)
            #expect(!tool.subtitle.isEmpty)
            #expect(!tool.symbolName.isEmpty)
            #expect(tool.minSize > 0)
            #expect(tool.minSize <= tool.defaultSize)
            #expect(tool.defaultSize <= tool.maxSize)
            #expect(tool.defaultWater >= 0.0 && tool.defaultWater <= 1.0)
            #expect(tool.defaultLoad >= 0.0 && tool.defaultLoad <= 1.0)

            if tool.category == .dryMedia {
                #expect(tool.isDryMedia)
                #expect(!tool.usesWater)
                #expect(!tool.usesPigmentLoad)
            } else {
                #expect(!tool.isDryMedia)
            }
            if tool.category == .masking {
                #expect(tool.isMasking)
                #expect(!tool.usesWater)
                #expect(!tool.usesPigmentLoad)
            } else {
                #expect(!tool.isMasking)
            }
        }

        // Verify newly added v2 atelier instruments
        #expect(ToolChoice.watercolorFilbert.category == .watercolor)
        #expect(ToolChoice.watercolorFan.category == .watercolor)
        #expect(ToolChoice.watercolorDryBristle.category == .watercolor)
        #expect(ToolChoice.watercolorSplatter.category == .watercolor)
        #expect(ToolChoice.gouacheOpaque.category == .gouacheInk)
        #expect(ToolChoice.sumiCalligraphy.category == .gouacheInk)
        #expect(ToolChoice.dipPenInk.category == .gouacheInk)
        #expect(ToolChoice.willowCharcoal.category == .dryMedia)
        #expect(ToolChoice.willowCharcoal.isDryMedia)

        // Masking fluid reserve tools (ADR-0009)
        #expect(ToolChoice.maskingFluid.rawValue == 18)
        #expect(ToolChoice.maskRemover.rawValue == 19)
        #expect(ToolChoice.maskingFluid.category == .masking)
        #expect(ToolChoice.maskRemover.medium == .masking)
        #expect(ToolCategoryChoice.masking.tools == [.maskingFluid, .maskRemover])
    }

    @Test("All 4 mixing tray modes map cleanly to FFI and preserve dirty-state semantics")
    func mixingTrayModesAndDirtyState() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        #expect(MixingTrayModeChoice.allCases.count == 4)
        #expect(MixingTrayModeChoice.mixBrush.ffiValue == 0)
        #expect(MixingTrayModeChoice.waterDropper.ffiValue == 1)
        #expect(MixingTrayModeChoice.cleanWipe.ffiValue == 2)
        #expect(MixingTrayModeChoice.sampleOnly.ffiValue == 3)

        for mode in MixingTrayModeChoice.allCases {
            #expect(!mode.label.isEmpty)
            #expect(!mode.menuLabel.isEmpty)
            #expect(!mode.symbolName.isEmpty)
            #expect(!mode.hintText.isEmpty)
        }

        // SampleOnly must NOT dirty the document
        model.createNewDocument(preset: .preset2K, support: .coldPress, warmth: 0.35)
        #expect(!model.hasUnsavedChanges)
        model.strokeMixingTray(x: 200, y: 200, prevX: 200, prevY: 200, pressure: 0.5, isStart: true, mode: .sampleOnly)
        #expect(!model.hasUnsavedChanges)

        // MixBrush, WaterDropper, and CleanWipe DO modify the porcelain tray and mark dirty
        for mutatingMode in [MixingTrayModeChoice.mixBrush, .waterDropper, .cleanWipe] {
            model.createNewDocument(preset: .preset2K, support: .coldPress, warmth: 0.35)
            model.mixingTrayMode = mutatingMode
            model.strokeMixingTray(x: 240, y: 240, prevX: 230, prevY: 230, pressure: 0.65, isStart: true)
            #expect(model.hasUnsavedChanges)
        }
    }

    @Test("Camera zoom, actual size, rotation helpers, and Atelier panel transitions behave consistently")
    func cameraHelpersAndAtelierChromeTransitions() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Zoom in / zoom out / actual size / rotate / reset
        let baseZoom = model.camera.zoom
        model.zoomIn()
        #expect(model.camera.zoom > baseZoom)
        model.zoomOut()
        #expect(abs(model.camera.zoom - baseZoom) < 1e-4)

        model.viewportViewSize = CGSize(width: 1440, height: 900)
        model.zoomToActualSize()
        #expect(model.camera.zoom > 1.5)

        model.rotateBy(degrees: 15.0)
        #expect(abs(model.camera.rotationDegrees - 15.0) < 0.2)
        model.rotateBy(degrees: -15.0)
        #expect(abs(model.camera.rotationRad) < 1e-4)

        model.resetCamera()
        #expect(model.camera.isDefault)

        // Brush Gallery, Physical Palette, Focus Mode & Canvas Touch-Down transitions
        model.toggleBrushGallery()
        #expect(model.isBrushGalleryOpen)
        #expect(model.selectedGalleryCategory == model.selectedTool.category)

        model.togglePalette()
        #expect(model.isPaletteOpen)
        #expect(!model.isBrushGalleryOpen)

        model.handleCanvasTouchDown()
        #expect(!model.isPaletteOpen)

        model.toggleBrushGallery()
        #expect(model.isBrushGalleryOpen)
        model.handleCanvasTouchDown()
        #expect(!model.isBrushGalleryOpen)

        model.toggleBrushGallery()
        model.toggleFocusMode()
        #expect(model.isFocusMode)
        #expect(!model.isBrushGalleryOpen)
        #expect(!model.isPaletteOpen)

        // All 4 cotton supports expose paper texture filenames
        let textures = Set(SupportKindChoice.allCases.map(\.paperTextureFilename))
        #expect(textures == ["paper_cold_press", "paper_rough", "paper_hot_press", "paper_warm_cream"])
    }

    @Test("Artist-First HUD: showTelemetryHUD defaults to false on clean UserDefaults and persists toggle")
    func telemetryHUDDefaultsToFalseAndPersists() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        #expect(model.showTelemetryHUD == false)
        model.showTelemetryHUD = true

        let reloaded = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: RecentDocumentsStore(defaults: defaults, storageKey: "test.model.recents2", requireExistingFiles: false),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir),
            systemRecentDocumentRecorder: { _ in }
        )
        #expect(reloaded.showTelemetryHUD == true)
    }

    @Test("Customizable 6-slot Favorites pinning/unpinning obeys 6-slot cap and persists across launches")
    func favoriteToolsPinningCapAndPersistence() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        #expect(model.favoriteTools.count == 6)
        #expect(model.favoriteTools == ToolChoice.favoriteStudioTools)

        // Unpin willowCharcoal -> drops to 5
        model.toggleFavoriteTool(.willowCharcoal)
        #expect(model.favoriteTools.count == 5)
        #expect(!model.isFavoriteTool(.willowCharcoal))

        // Pin dipPenInk -> back to 6
        model.toggleFavoriteTool(.dipPenInk)
        #expect(model.favoriteTools.count == 6)
        #expect(model.isFavoriteTool(.dipPenInk))
        #expect(model.favoriteSlotNumber(for: .dipPenInk) == 6)

        // Pin sumiCalligraphy when already at 6 -> replaces tail and preserves strict 6-slot cap
        model.toggleFavoriteTool(.sumiCalligraphy)
        #expect(model.favoriteTools.count == 6)
        #expect(model.isFavoriteTool(.sumiCalligraphy))
        #expect(!model.isFavoriteTool(.dipPenInk))

        // Reload fresh StudioModel with same UserDefaults -> exact customized favorites restored
        let reloaded = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: RecentDocumentsStore(defaults: defaults, storageKey: "test.model.recents3", requireExistingFiles: false),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir),
            systemRecentDocumentRecorder: { _ in }
        )
        #expect(reloaded.favoriteTools == model.favoriteTools)
        #expect(reloaded.isFavoriteTool(.sumiCalligraphy))

        // Unpinning down to 1 never empties favorites completely
        for tool in reloaded.favoriteTools.dropFirst() {
            reloaded.toggleFavoriteTool(tool)
        }
        #expect(reloaded.favoriteTools.count == 1)
        let lastRemaining = reloaded.favoriteTools[0]
        reloaded.toggleFavoriteTool(lastRemaining)
        #expect(reloaded.favoriteTools.count == 1)
    }

    @Test("8 Saved Mixture ceramic mini-wells support save, load, clear, and persistence")
    func savedMixtureWellsSaveLoadClearAndPersistence() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        #expect(model.savedMixtures.count == 8)
        #expect(model.savedMixtures.allSatisfy { $0 == nil })

        // Clean water should refuse saving
        model.rinseBrush()
        #expect(model.saveActiveMixture() == nil)

        // Build a 2-pigment mixture and save into first free well (0)
        var mixA = PigmentRecipeModel(slots: Array(repeating: 0, count: 16), water: 0.58, load: 0.82)
        mixA.slots[0] = 0.65
        mixA.slots[5] = 0.35
        model.applyRecipe(mixA)
        let slot0 = model.saveActiveMixture()
        #expect(slot0 == 0)
        #expect(model.savedMixtures[0] != nil)
        #expect(abs((model.savedMixtures[0]?.recipe.slots[0] ?? 0) - 0.65) < 1e-4)
        #expect(abs((model.savedMixtures[0]?.recipe.slots[5] ?? 0) - 0.35) < 1e-4)

        // Save another mixture directly into well 7
        model.selectPigmentWell(slot: 9)
        let slot7 = model.saveActiveMixture(into: 7)
        #expect(slot7 == 7)
        #expect(model.savedMixtures[7]?.recipe.dominantSlot == 9)

        // Verify persistence in fresh StudioModel
        let reloaded = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: RecentDocumentsStore(defaults: defaults, storageKey: "test.model.recents4", requireExistingFiles: false),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir),
            systemRecentDocumentRecorder: { _ in }
        )
        #expect(reloaded.savedMixtures.count == 8)
        #expect(reloaded.savedMixtures[0]?.recipe == model.savedMixtures[0]?.recipe)
        #expect(reloaded.savedMixtures[7]?.recipe.dominantSlot == 9)

        // Load saved well 0 back into active recipe
        #expect(reloaded.loadSavedMixture(at: 0))
        #expect(abs(reloaded.activeRecipe.slots[0] - 0.65) < 1e-4)
        #expect(abs(reloaded.activeRecipe.slots[5] - 0.35) < 1e-4)

        // Clear well 0 -> empty, loading returns false
        reloaded.clearSavedMixture(at: 0)
        #expect(reloaded.savedMixtures[0] == nil)
        #expect(!reloaded.loadSavedMixture(at: 0))
    }

    @Test("BrushDynamicsModel sanitizes bounds/NaNs, round-trips C ABI, and resets cleanly")
    func brushDynamicsClampingAndReset() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        #expect(BrushDynamicsModel.default.isDefault)

        let extreme = BrushDynamicsModel(
            opacity: -2.0,
            flow: 5.0,
            granulationBoost: Float.nan,
            spacingScale: 10.0,
            jitter: Float.infinity
        )
        #expect(abs(extreme.opacity - 0.05) < 1e-5)
        #expect(abs(extreme.flow - 1.0) < 1e-5)
        #expect(abs(extreme.granulationBoost - 0.0) < 1e-5)
        #expect(abs(extreme.spacingScale - 2.50) < 1e-5)
        #expect(abs(extreme.jitter - 0.0) < 1e-5)
        #expect(!extreme.isDefault)

        let lowSpacing = BrushDynamicsModel(spacingScale: 0.01)
        #expect(abs(lowSpacing.spacingScale - 0.40) < 1e-5)

        let custom = BrushDynamicsModel(
            opacity: 0.72,
            flow: 0.64,
            granulationBoost: 0.48,
            spacingScale: 1.35,
            jitter: 0.25
        )
        let roundTripped = BrushDynamicsModel(cValue: custom.ffiValue)
        #expect(roundTripped == custom)

        model.selectTool(.watercolorRound)
        model.brushDynamics = custom
        #expect(model.brushDynamics == custom)

        // Per-tool dynamics memory isolates across brush switches
        model.selectTool(.gouacheOpaque)
        #expect(model.brushDynamics.isDefault)
        model.selectTool(.watercolorRound)
        #expect(model.brushDynamics == custom)

        model.resetBrushDynamics()
        #expect(model.brushDynamics.isDefault)
    }

    @Test("Retina 672px mixing tray ABI, authentic non-truncated labels, and Reference physical pigment matcher")
    func retinaTrayLabelsAndReferenceMatcher() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Retina 672px mixing tray & synchronized brush radius
        #expect(EngineBridge.mixingTrayDimension == 672)
        let rLow = EngineBridge.mixingTrayBrushRadiusNorm(pressure: 0.2, mode: .mixBrush)
        let rHigh = EngineBridge.mixingTrayBrushRadiusNorm(pressure: 0.9, mode: .mixBrush)
        #expect(rLow > 0 && rHigh > rLow && rHigh < 0.25)

        // Non-confusing Mop icon & zero abbreviated truncations
        #expect(ToolChoice.watercolorMop.symbolName != "drop.triangle.fill")
        #expect(ToolChoice.willowCharcoal.compactChipLabel == StudioL10n.string("Carbón"))
        #expect(ToolChoice.kneadedEraser.compactChipLabel == StudioL10n.string("Borrador"))
        #expect(HandednessChoice.rightHanded.label == StudioL10n.string("Diestro"))
        #expect(HandednessChoice.leftHanded.label == StudioL10n.string("Zurdo"))

        // Reference physical pigment matcher maps Ultramarine blue P3 sample cleanly
        if let pb29 = model.factoryPigments.first {
            let matched = model.matchPhysicalRecipe(
                displayP3Red: pb29.previewR,
                green: pb29.previewG,
                blue: pb29.previewB
            )
            #expect(!matched.isCleanWater)
            #expect(matched.totalWeight > 0.95)
            model.applyReferenceSampledColor(
                displayP3Red: pb29.previewR,
                green: pb29.previewG,
                blue: pb29.previewB
            )
            #expect(model.lastReferenceSampledColor != nil)
            #expect(!model.activeRecipe.isCleanWater)
        }

        // Safe insets update & resetRotation
        let insets = ViewportSafeInsetsModel(top: 56, left: 272, bottom: 16, right: 16)
        model.updateViewportSafeInsets(insets)
        #expect(model.camera.safeInsets == insets)
        model.rotateBy(degrees: 30)
        #expect(abs(model.camera.rotationDegrees - 30.0) < 0.5)
        model.resetRotation()
        #expect(abs(model.camera.rotationRad) < 1e-4)
        #expect(model.camera.safeInsets == insets)
    }

    @Test("Mixing tray FFI exposes 5 sculpted porcelain well centers and snaps divider coordinates cleanly")
    func mixingTrayWellCentersAndDividerSnap() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let centers = EngineBridge.mixingTrayWellCenters()
        #expect(centers.count == 5)

        let expected: [(Float, Float)] = [
            (72.96, 128.0),
            (190.72, 128.0),
            (321.28, 128.0),
            (439.04, 128.0),
            (256.0, 373.76),
        ]
        for (actual, exp) in zip(centers, expected) {
            #expect(abs(actual.0 - exp.0) < 0.05)
            #expect(abs(actual.1 - exp.1) < 0.05)
        }

        // Legacy divider coordinates (132, 128) and (256, 128) must snap strictly inside valid wells (< 5)
        let snap132 = EngineBridge.snapMixingTrayPoint(x: 132.0, y: 128.0)
        #expect(snap132.wellID < 5)
        #expect(snap132.x.isFinite && snap132.y.isFinite)
        #expect(abs(snap132.x - 132.0) > 1.0)

        let snap256 = EngineBridge.snapMixingTrayPoint(x: 256.0, y: 128.0)
        #expect(snap256.wellID < 5)
        #expect(snap256.x.isFinite && snap256.y.isFinite)
        #expect(abs(snap256.x - 256.0) > 1.0)

        // Deposit through StudioModel works both with auto-cycling wells and divider snap coordinates
        model.createNewDocument(preset: .preset2K, support: .coldPress, warmth: 0.35)
        #expect(!model.hasUnsavedChanges)
        model.depositPigmentOnTray(slot: 0)
        #expect(model.hasUnsavedChanges)
        model.depositPigmentOnTray(slot: 2, x: 132.0, y: 128.0)
        #expect(model.activeRecipe.dominantSlot == 2)
    }

    @Test("Saved mixtures persist by stable pigment key, decode legacy JSON, use safe LRU, and persist tool memories")
    func savedMixturesStableKeyLRUAndToolMemoryPersistence() throws {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Verify duplicate PBr7 codes have distinct stable keys (Burnt Umber slot 2 vs Burnt Sienna slot 10)
        let umber = try #require(model.pigmentMetadata(forSlot: 2))
        let sienna = try #require(model.pigmentMetadata(forSlot: 10))
        #expect(umber.code == "PBr7")
        #expect(sienna.code == "PBr7")
        #expect(umber.stableKey != sienna.stableKey)

        // Save mixture combining both PBr7 pigments and verify stableKey mapping survives roundtrip
        var earthMix = PigmentRecipeModel(slots: Array(repeating: 0, count: 16), water: 0.60, load: 0.80)
        earthMix.slots[2] = 0.70
        earthMix.slots[10] = 0.30
        model.applyRecipe(earthMix)
        let savedIdx = try #require(model.saveActiveMixture(into: 0))
        #expect(savedIdx == 0)
        let savedEntry = try #require(model.savedMixtures[0])
        #expect(abs((savedEntry.pigmentWeightsByKey?[umber.stableKey] ?? 0) - 0.70) < 1e-4)
        #expect(abs((savedEntry.pigmentWeightsByKey?[sienna.stableKey] ?? 0) - 0.30) < 1e-4)

        // Legacy SavedMixtureSlot JSON (without pigmentWeightsByKey or lastUsedTimestamp) must decode cleanly
        let legacyJSON = """
        {
          "id": 3,
          "name": "Veladura heredada",
          "recipeSlots": [0.8, 0.2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
          "water": 0.7,
          "load": 0.6,
          "previewR": 0.2,
          "previewG": 0.4,
          "previewB": 0.6
        }
        """
        let decodedLegacy = try JSONDecoder().decode(SavedMixtureSlot.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.pigmentWeightsByKey == nil)
        #expect(decodedLegacy.lastUsedTimestamp == 0.0)
        let legacyResolved = decodedLegacy.resolvedRecipe(catalog: model.factoryPigments)
        #expect(abs(legacyResolved.slots[0] - 0.8) < 1e-4)
        #expect(abs(legacyResolved.slots[1] - 0.2) < 1e-4)

        // Fill remaining 7 slots (slots 1..7)
        for i in 1..<StudioModel.savedMixtureSlotCount {
            model.selectPigmentWell(slot: i)
            let idx = model.saveActiveMixture()
            #expect(idx == i)
        }
        let slot1OldName = try #require(model.savedMixtures[1]?.name)

        // Load slot 0 -> updates its LRU timestamp so slot 1 becomes the least-recently-used slot!
        #expect(model.loadSavedMixture(at: 0))

        // Saving a 9th mixture must replace slot 1 (LRU), NOT slot 0, and announce the replacement in toast
        model.selectPigmentWell(slot: 12)
        let replacedIdx = model.saveActiveMixture()
        #expect(replacedIdx == 1)
        #expect(model.savedMixtures[0]?.pigmentWeightsByKey?[umber.stableKey] != nil)
        #expect(model.savedMixtures[1]?.recipe.dominantSlot == 12)
        #expect(model.toast?.message == StudioL10n.string("Pocillo \(2) reemplazado"))
        #expect(model.toast?.detail == StudioL10n.string("Reemplazó «\(slot1OldName)»"))

        // Per-tool memories & Limited Harmony persist across StudioModel relaunch
        model.selectTool(.watercolorRound)
        model.brushSize = 84.0
        model.brushWater = 0.77
        model.brushLoad = 0.55
        model.brushDynamics = BrushDynamicsModel(opacity: 0.80, flow: 0.70, granulationBoost: 0.40, spacingScale: 1.20, jitter: 0.15)
        model.selectTool(.graphite2B)
        model.brushSize = 18.0
        model.brushLoad = 0.64
        model.setLimitedHarmonyEnabled(true)
        model.flushPendingToolMemoryPersistence()

        let relaunched = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: RecentDocumentsStore(defaults: defaults, storageKey: "test.model.recents.w2", requireExistingFiles: false),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir),
            systemRecentDocumentRecorder: { _ in }
        )
        #expect(relaunched.isLimitedHarmonyEnabled == true)
        #expect(abs(relaunched.brushSize - 84.0) < 1e-4)
        #expect(abs(relaunched.brushWater - 0.77) < 1e-4)
        #expect(abs(relaunched.brushLoad - 0.55) < 1e-4)
        #expect(abs(relaunched.brushDynamics.opacity - 0.80) < 1e-4)
        relaunched.selectTool(.graphite2B)
        #expect(abs(relaunched.brushSize - 18.0) < 1e-4)
        #expect(abs(relaunched.brushLoad - 0.64) < 1e-4)

        // Resetting active tool persists immediately
        relaunched.resetActiveToolToDefaults()
        let relaunched2 = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: RecentDocumentsStore(defaults: defaults, storageKey: "test.model.recents.w2b", requireExistingFiles: false),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir),
            systemRecentDocumentRecorder: { _ in }
        )
        relaunched2.selectTool(.graphite2B)
        #expect(abs(relaunched2.brushSize - ToolChoice.graphite2B.defaultSize) < 1e-4)
        #expect(abs(relaunched2.brushLoad - ToolChoice.graphite2B.defaultLoad) < 1e-4)
    }

    @Test("Linear Beer-Lambert reference sampler recovers pure factory pigments, excludes Titanium White in watercolor, and averages 5x5")
    func linearBeerLambertReferenceSamplerAnd5x5Averaging() throws {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        model.selectTool(.watercolorRound)

        // Every non-white factory pigment (slots 0..<13) must recover itself as dominant (>= 0.85) with ZERO Titanium White (slot 13)
        for pigment in model.factoryPigments where pigment.id != 13 {
            let detailed = model.matchPhysicalRecipeDetailed(
                displayP3Red: pigment.previewR,
                green: pigment.previewG,
                blue: pigment.previewB
            )
            #expect(detailed.recipe.dominantSlot == pigment.id)
            #expect(detailed.recipe.slots[pigment.id] >= 0.85)
            #expect(detailed.recipe.slots[13] == 0.0)
            #expect(detailed.deltaE < 6.0)
        }

        // Pale / pastel targets under watercolor must NEVER mix Titanium White (slot 13)
        for (r, g, b) in [(Float(0.76), Float(0.86), Float(0.95)), (0.93, 0.81, 0.74), (0.85, 0.92, 0.84)] {
            let recipe = model.matchPhysicalRecipe(displayP3Red: r, green: g, blue: b)
            #expect(recipe.slots[13] == 0.0)
        }

        // Gouache Opaque DOES allow Titanium White (slot 13) for bright paper-white highlights
        model.selectTool(.gouacheOpaque)
        let whiteGouache = model.matchPhysicalRecipe(displayP3Red: 0.97, green: 0.97, blue: 0.96)
        #expect(whiteGouache.dominantSlot == 13)

        // Cached 5x5 sampler averages out single-pixel noise & sets target + achieved + ΔE
        model.selectTool(.watercolorRound)
        let pb29 = try #require(model.factoryPigments.first)
        let w = 16
        let h = 16
        let rByte = UInt8((min(max(pb29.previewR, 0), 1) * 255.0).rounded())
        let gByte = UInt8((min(max(pb29.previewG, 0), 1) * 255.0).rounded())
        let bByte = UInt8((min(max(pb29.previewB, 0), 1) * 255.0).rounded())
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            rgba[i * 4] = rByte
            rgba[i * 4 + 1] = gByte
            rgba[i * 4 + 2] = bByte
            rgba[i * 4 + 3] = 255
        }
        // Inject a bright white hot pixel right at center (8, 8) to test 5x5 noise suppression
        let centerIdx = (8 * w + 8) * 4
        rgba[centerIdx] = 255
        rgba[centerIdx + 1] = 255
        rgba[centerIdx + 2] = 255
        let bitmap = try #require(ReferenceSamplingBitmap(width: w, height: h, rgba8: rgba))
        model.setReferenceSamplingBitmapForTesting(bitmap)

        let sampled = try #require(model.sampleReferenceColor(atNormalized: CGPoint(x: 0.53, y: 0.53)))
        #expect(sampled.b > sampled.r + 0.25)
        #expect(model.activeRecipe.dominantSlot == 0)
        #expect(model.activeRecipe.slots[13] == 0.0)
        #expect(model.lastReferenceSampledColor != nil)
        #expect(model.lastReferenceAchievedColor != nil)
        #expect(model.lastReferenceDeltaE != nil)

        // Pan clamping always keeps >= 25% of reference image visible
        let clampedPan = StudioModel.clampedReferencePanOffset(
            CGSize(width: 9999, height: -9999),
            fittedSize: CGSize(width: 300, height: 240),
            zoom: 2.0,
            viewportSize: CGSize(width: 340, height: 320)
        )
        #expect(clampedPan.width <= 320.0 + 1e-4)
        #expect(clampedPan.height >= -280.0 - 1e-4)

        // ReferenceToneMode stays synced with referenceGrayscale
        model.referenceToneMode = .posterize3
        #expect(model.referenceGrayscale == true)
        model.referenceToneMode = .original
        #expect(model.referenceGrayscale == false)
    }

    @Test("Radial menu clamps edge origins identically for display & hit-testing and resolves all 8 fixed sectors")
    func radialMenuEdgeClampingAnd8Sectors() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let container = CGSize(width: 1440, height: 900)
        let pad = RadialMenuState.defaultRingRadius + RadialMenuState.defaultEdgeMargin

        // Top-left corner (4, 4) -> clamped cleanly inside margins
        model.openRadialMenu(at: CGPoint(x: 4, y: 4), in: container)
        let expectedTL = RadialMenuState.clampedCenter(for: CGPoint(x: 4, y: 4), in: container)
        #expect(model.radialMenu.isOpen)
        #expect(model.radialMenu.center == expectedTL)
        #expect(model.radialMenu.centerYDown == expectedTL)
        #expect(abs(expectedTL.x - pad) < 1e-4)
        #expect(abs(expectedTL.y - pad) < 1e-4)
        // Idempotent when re-clamped by view
        #expect(RadialMenuState.clampedCenter(for: model.radialMenu.center, in: container) == expectedTL)

        // Bottom-right corner (1436, 896) -> clamped cleanly inside margins
        model.openRadialMenu(at: CGPoint(x: 1436, y: 896), in: container)
        let expectedBR = RadialMenuState.clampedCenter(for: CGPoint(x: 1436, y: 896), in: container)
        #expect(model.radialMenu.center == expectedBR)
        #expect(abs(expectedBR.x - (container.width - pad)) < 1e-4)
        #expect(abs(expectedBR.y - (container.height - pad)) < 1e-4)

        // All 8 fixed sectors resolve accurately around the clamped origin
        let origin = model.radialMenu.center
        for expectedSector in 0..<RadialMenuState.sectorCount {
            let angle = RadialMenuState.angleRadians(forSector: expectedSector)
            let ptr = CGPoint(
                x: origin.x + CGFloat(cos(angle)) * RadialMenuState.defaultRingRadius,
                y: origin.y + CGFloat(sin(angle)) * RadialMenuState.defaultRingRadius
            )
            let resolved = RadialMenuState.resolveSectorIndex(from: origin, pointer: ptr)
            #expect(resolved == expectedSector)
        }

        // Center dead-zone and far-outside return nil
        #expect(RadialMenuState.resolveSectorIndex(from: origin, pointer: CGPoint(x: origin.x + 10, y: origin.y)) == nil)
        #expect(RadialMenuState.resolveSectorIndex(from: origin, pointer: CGPoint(x: origin.x + 240, y: origin.y)) == nil)

        // Release outcome classifies center tap-stay, sector commit, and outside cancel cleanly
        #expect(
            RadialMenuState.resolveReleaseOutcome(from: origin, pointer: CGPoint(x: origin.x + 12, y: origin.y - 8))
                == .keepOpenInCenter
        )
        #expect(
            RadialMenuState.resolveReleaseOutcome(from: origin, pointer: CGPoint(x: origin.x, y: origin.y - 90))
                == .selectSector(0)
        )
        #expect(
            RadialMenuState.resolveReleaseOutcome(from: origin, pointer: CGPoint(x: origin.x + 240, y: origin.y))
                == .cancelOutside
        )

        // openRadialMenu(isDragActive:) and closeRadialMenu() reset all transient fields atomically
        model.openRadialMenu(at: CGPoint(x: 600, y: 450), in: container, isDragActive: true)
        model.radialMenu.hoveredIndex = 3
        #expect(model.radialMenu.isOpen)
        #expect(model.radialMenu.isDragActive)
        #expect(model.radialMenu.hoveredIndex == 3)
        model.closeRadialMenu()
        #expect(!model.radialMenu.isOpen)
        #expect(!model.radialMenu.isDragActive)
        #expect(model.radialMenu.hoveredIndex == nil)

        // 3 recent tools strictly exclude selectedTool and are always distinct across every instrument
        for tool in ToolChoice.allCases {
            model.selectTool(tool)
            let recents = model.radialRecentTools
            #expect(recents.count == 3)
            #expect(Set(recents).count == 3)
            #expect(!recents.contains(tool))
        }
    }

    @Test("Discrete telemetry properties decouple chrome updates from high-frequency FPS/frame-time jitter")
    func discreteTelemetryDecouplesFpsJitter() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        model.showTelemetryHUD = false
        var first = TelemetrySnapshot()
        first.fps = 119.4
        first.gpuFrameMs = 2.1
        first.canUndo = true
        first.canRedo = false
        first.wetStatus = .wetActive
        first.layerCount = 3
        first.activeRecipeR = 0.25
        first.activeRecipeG = 0.50
        first.activeRecipeB = 0.85
        model.handlePolledTelemetry(first)

        #expect(model.canUndo)
        #expect(!model.canRedo)
        #expect(model.wetStatus == .wetActive)
        #expect(model.telemetryLayerCount == 3)
        #expect(abs(model.telemetryActiveRecipeR - 0.25) < 1e-5)

        // Pure FPS/ms jitter when telemetry HUD is hidden should not churn `model.telemetry`
        var jitterOnly = first
        jitterOnly.fps = 120.2
        jitterOnly.gpuFrameMs = 2.4
        model.handlePolledTelemetry(jitterOnly)
        #expect(abs(model.telemetry.fps - 119.4) < 1e-4)

        // When telemetry HUD is enabled, FPS/ms updates flow straight through
        model.showTelemetryHUD = true
        model.handlePolledTelemetry(jitterOnly)
        #expect(abs(model.telemetry.fps - 120.2) < 1e-4)
    }

    @Test("Paper humidity clamps during drag without dirtying and commits wet/dry physics with two-way sync")
    func paperHumidityCommitAndTwoWaySync() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Default ambient humidity
        #expect(abs(model.paperHumidity - 0.35) < 1e-5)
        #expect(!model.hasUnsavedChanges)

        // Smooth drag clamping does not dirty document or flood undo
        model.paperHumidity = 0.72
        #expect(abs(model.paperHumidity - 0.72) < 1e-5)
        #expect(!model.hasUnsavedChanges)

        model.paperHumidity = 1.65
        #expect(abs(model.paperHumidity - 1.0) < 1e-5)
        model.paperHumidity = -0.40
        #expect(abs(model.paperHumidity - 0.0) < 1e-5)
        model.paperHumidity = 0.55
        model.paperHumidity = Float.nan
        #expect(abs(model.paperHumidity - 0.55) < 1e-5)
        #expect(!model.hasUnsavedChanges)

        // Committing >= 0.05 applies wetEntireSupport and marks dirty
        model.commitPaperHumidity(0.78)
        #expect(abs(model.paperHumidity - 0.78) < 1e-5)
        #expect(model.hasUnsavedChanges)
        #expect(model.toast?.message != StudioL10n.string("Secado físico completado"))

        // Boundary 0.05 still wets rather than drying
        model.createNewDocument(preset: .preset2K, support: .coldPress, warmth: 0.35)
        model.toast = nil
        model.commitPaperHumidity(0.05)
        #expect(abs(model.paperHumidity - 0.05) < 1e-5)
        #expect(model.hasUnsavedChanges)
        #expect(model.toast?.message != StudioL10n.string("Secado físico completado"))

        // Committing > 1.0 clamps to 1.0 and wets
        model.commitPaperHumidity(1.9)
        #expect(abs(model.paperHumidity - 1.0) < 1e-5)

        // Committing < 0.05 triggers dryInstantly and syncs humidity to 0.0
        model.createNewDocument(preset: .preset2K, support: .coldPress, warmth: 0.35)
        model.paperHumidity = 0.60
        model.commitPaperHumidity(0.04)
        #expect(abs(model.paperHumidity - 0.0) < 1e-5)
        #expect(model.hasUnsavedChanges)
        #expect(model.toast?.message == StudioL10n.string("Secado físico completado"))

        // Negative and NaN commit values clamp safely to dry path
        model.paperHumidity = 0.80
        model.commitPaperHumidity(-0.25)
        #expect(abs(model.paperHumidity - 0.0) < 1e-5)
        model.paperHumidity = 0.80
        model.commitPaperHumidity(Float.nan)
        #expect(abs(model.paperHumidity - 0.0) < 1e-5)

        // Direct wetEntireSupport and dryInstantly keep paperHumidity synced
        model.wetEntireSupport()
        #expect(abs(model.paperHumidity - 0.65) < 1e-5)
        model.wetEntireSupport(amount: 0.92)
        #expect(abs(model.paperHumidity - 0.92) < 1e-5)
        model.wetEntireSupport(amount: 2.0)
        #expect(abs(model.paperHumidity - 1.0) < 1e-5)
        model.dryInstantly()
        #expect(abs(model.paperHumidity - 0.0) < 1e-5)
    }

    @Test("Gravity tilt fraction ramps 0..45° downward from flat, preserves azimuth, and resets below deadzone")
    func gravityTiltFractionRampAndAzimuthPreservation() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Starts flat
        #expect(abs(model.gravityTiltFraction - 0.0) < 1e-5)
        #expect(abs(model.gravityAngleDegrees - 0.0) < 1e-5)

        // From flat, tilting defaults straight downward (0, 1)
        model.setGravityTiltFraction(0.5)
        #expect(abs(model.gravityX - 0.0) < 1e-5)
        #expect(abs(model.gravityY - 0.5) < 1e-5)
        #expect(abs(model.gravityTiltFraction - 0.5) < 1e-4)
        #expect(abs(model.gravityAngleDegrees - 22.5) < 1e-3)

        // Values > 1.0 clamp to 45° full tilt
        model.setGravityTiltFraction(1.4)
        #expect(abs(model.gravityX - 0.0) < 1e-5)
        #expect(abs(model.gravityY - 1.0) < 1e-5)
        #expect(abs(model.gravityTiltFraction - 1.0) < 1e-4)
        #expect(abs(model.gravityAngleDegrees - 45.0) < 1e-3)

        // Preserve existing non-vertical unit azimuth when ramping magnitude
        model.setGravity(x: 0.3, y: 0.4) // mag = 0.5, unit = (0.6, 0.8)
        model.setGravityTiltFraction(0.8)
        #expect(abs(model.gravityX - 0.48) < 1e-4)
        #expect(abs(model.gravityY - 0.64) < 1e-4)
        #expect(abs(model.gravityTiltFraction - 0.8) < 1e-4)
        #expect(abs(model.gravityAngleDegrees - 36.0) < 1e-2)

        // Preserve negative-quadrant azimuth
        model.setGravity(x: -0.4, y: -0.3) // mag = 0.5, unit = (-0.8, -0.6)
        model.setGravityTiltFraction(0.25)
        #expect(abs(model.gravityX - (-0.2)) < 1e-4)
        #expect(abs(model.gravityY - (-0.15)) < 1e-4)
        #expect(abs(model.gravityTiltFraction - 0.25) < 1e-4)

        // Deadzone (< 0.04), negative, and NaN reset cleanly to 0° flat
        model.setGravityTiltFraction(0.039)
        #expect(abs(model.gravityX) < 1e-5)
        #expect(abs(model.gravityY) < 1e-5)
        #expect(abs(model.gravityTiltFraction) < 1e-5)
        #expect(abs(model.gravityAngleDegrees) < 1e-5)

        model.setGravityTiltFraction(0.6)
        model.setGravityTiltFraction(-0.5)
        #expect(abs(model.gravityTiltFraction) < 1e-5)

        model.setGravityTiltFraction(0.6)
        model.setGravityTiltFraction(Float.nan)
        #expect(abs(model.gravityTiltFraction) < 1e-5)
    }

    @Test("Wet-on-wet flow toggle mirrors dryingPaused bidirectionally")
    func wetOnWetFlowMirrorsDryingPaused() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        #expect(!model.dryingPaused)
        #expect(!model.wetOnWetFlowEnabled)

        model.wetOnWetFlowEnabled = true
        #expect(model.dryingPaused)
        #expect(model.wetOnWetFlowEnabled)

        model.dryingPaused = false
        #expect(!model.wetOnWetFlowEnabled)

        model.dryingPaused = true
        #expect(model.wetOnWetFlowEnabled)

        model.wetOnWetFlowEnabled = false
        #expect(!model.dryingPaused)
        #expect(!model.wetOnWetFlowEnabled)
    }

    @Test("Dry brush friction applies dry-tooth dynamics, restores pre-friction state, and tracks tool switches/resets")
    func dryBrushFrictionToggleRestoreAndToolConsistency() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        model.selectTool(.watercolorRound)
        #expect(!model.dryBrushFrictionEnabled)

        // Customize non-friction and pre-friction dynamics before toggling ON
        let preCustom = BrushDynamicsModel(
            opacity: 0.78,
            flow: 0.66,
            granulationBoost: 0.45,
            spacingScale: 1.12,
            jitter: 0.08
        )
        model.brushDynamics = preCustom
        #expect(!model.dryBrushFrictionEnabled)

        // Toggle ON applies minimum dry-tooth spacing & jitter while keeping other fields intact
        model.dryBrushFrictionEnabled = true
        #expect(model.dryBrushFrictionEnabled)
        #expect(abs(model.brushDynamics.spacingScale - 1.38) < 1e-4)
        #expect(abs(model.brushDynamics.jitter - 0.24) < 1e-4)
        #expect(abs(model.brushDynamics.opacity - 0.78) < 1e-4)
        #expect(abs(model.brushDynamics.flow - 0.66) < 1e-4)
        #expect(abs(model.brushDynamics.granulationBoost - 0.45) < 1e-4)

        // Idempotent re-enabling does not overwrite remembered pre-friction values
        model.dryBrushFrictionEnabled = true
        #expect(model.dryBrushFrictionEnabled)

        // Switching tools reflects each tool's own state independently
        model.selectTool(.gouacheOpaque)
        #expect(!model.dryBrushFrictionEnabled)
        #expect(model.brushDynamics.isDefault)

        // Returning to Watercolor Round preserves active friction and remembered baseline
        model.selectTool(.watercolorRound)
        #expect(model.dryBrushFrictionEnabled)
        #expect(abs(model.brushDynamics.spacingScale - 1.38) < 1e-4)
        #expect(abs(model.brushDynamics.jitter - 0.24) < 1e-4)

        // Toggle OFF restores exact pre-friction (spacingScale, jitter) while keeping opacity/flow/granulation
        model.dryBrushFrictionEnabled = false
        #expect(!model.dryBrushFrictionEnabled)
        #expect(abs(model.brushDynamics.spacingScale - 1.12) < 1e-4)
        #expect(abs(model.brushDynamics.jitter - 0.08) < 1e-4)
        #expect(abs(model.brushDynamics.opacity - 0.78) < 1e-4)
        #expect(abs(model.brushDynamics.flow - 0.66) < 1e-4)
        #expect(abs(model.brushDynamics.granulationBoost - 0.45) < 1e-4)

        // Higher pre-existing spacingScale is preserved via max(..., 1.38) and restored on OFF
        model.brushDynamics = BrushDynamicsModel(spacingScale: 1.85, jitter: 0.05)
        #expect(!model.dryBrushFrictionEnabled)
        model.dryBrushFrictionEnabled = true
        #expect(model.dryBrushFrictionEnabled)
        #expect(abs(model.brushDynamics.spacingScale - 1.85) < 1e-4)
        #expect(abs(model.brushDynamics.jitter - 0.24) < 1e-4)
        model.dryBrushFrictionEnabled = false
        #expect(!model.dryBrushFrictionEnabled)
        #expect(abs(model.brushDynamics.spacingScale - 1.85) < 1e-4)
        #expect(abs(model.brushDynamics.jitter - 0.05) < 1e-4)

        // Manual dynamics >= threshold with no saved baseline fall back to (1.0, 0.0) when toggled OFF
        model.selectTool(.watercolorFlat)
        model.brushDynamics = BrushDynamicsModel(spacingScale: 1.60, jitter: 0.40)
        #expect(model.dryBrushFrictionEnabled)
        model.dryBrushFrictionEnabled = false
        #expect(!model.dryBrushFrictionEnabled)
        #expect(abs(model.brushDynamics.spacingScale - 1.0) < 1e-4)
        #expect(abs(model.brushDynamics.jitter - 0.0) < 1e-4)

        // resetActiveToolToDefaults clears friction and saved pre-friction baseline
        model.selectTool(.watercolorRound)
        model.dryBrushFrictionEnabled = true
        #expect(model.dryBrushFrictionEnabled)
        model.resetActiveToolToDefaults()
        #expect(!model.dryBrushFrictionEnabled)
        #expect(model.brushDynamics.isDefault)
    }

    @Test("Brush size tiers compute closest tier and map 0/1/2 cleanly across all 20 instruments")
    func brushSizeTiersAcrossAllTools() {
        #expect(ToolChoice.allCases.count == 20)
        #expect(ToolChoice.maskingTools.count == 2)
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let expectedFractions: [(tier: Int, fraction: Float)] = [
            (0, 0.18),
            (1, 0.48),
            (2, 0.82),
        ]

        for tool in ToolChoice.allCases {
            model.selectTool(tool)
            let span = tool.maxSize - tool.minSize
            for (tier, fraction) in expectedFractions {
                model.selectBrushSizeTier(tier)
                let expectedSize = tool.minSize + span * fraction
                #expect(abs(model.brushSize - expectedSize) < 1e-3)
                #expect(model.activeBrushSizeTier == tier)
            }
        }

        // Verify exact threshold boundaries (< 0.33 -> 0, < 0.65 -> 1, else 2) and tier clamping
        model.selectTool(.watercolorRound)
        let lo = ToolChoice.watercolorRound.minSize
        let span = ToolChoice.watercolorRound.maxSize - lo

        model.brushSize = lo + span * 0.32
        #expect(model.activeBrushSizeTier == 0)
        model.brushSize = lo + span * 0.34
        #expect(model.activeBrushSizeTier == 1)
        model.brushSize = lo + span * 0.64
        #expect(model.activeBrushSizeTier == 1)
        model.brushSize = lo + span * 0.66
        #expect(model.activeBrushSizeTier == 2)

        model.selectBrushSizeTier(-3)
        #expect(model.activeBrushSizeTier == 0)
        model.selectBrushSizeTier(9)
        #expect(model.activeBrushSizeTier == 2)
    }

    @Test("Quick stroke styles toggle fluid wash, dry texture/graphite, and Brush Gallery")
    func quickStrokeStyleSelection() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Style 0: Lavado fluido toggles Mop <-> Round
        model.selectTool(.watercolorRound)
        model.selectQuickStrokeStyle(0)
        #expect(model.selectedTool == .watercolorMop)
        model.selectQuickStrokeStyle(0)
        #expect(model.selectedTool == .watercolorRound)

        // Style 1: Textura seca / grafito enters Graphite 2B, then toggles with Dry Bristle
        model.selectQuickStrokeStyle(1)
        #expect(model.selectedTool == .graphite2B)
        model.selectQuickStrokeStyle(1)
        #expect(model.selectedTool == .watercolorDryBristle)
        model.selectQuickStrokeStyle(1)
        #expect(model.selectedTool == .graphite2B)

        // Returning to Style 0 from dry media selects Mop
        model.selectQuickStrokeStyle(0)
        #expect(model.selectedTool == .watercolorMop)

        // Style 2: Galería de 20 útiles toggles Brush Gallery
        #expect(!model.isBrushGalleryOpen)
        model.selectQuickStrokeStyle(2)
        #expect(model.isBrushGalleryOpen)
        model.selectQuickStrokeStyle(2)
        #expect(!model.isBrushGalleryOpen)
    }

    @Test("Canvas preset change stages confirmation non-destructively and only resets after explicit confirmation")
    func nonDestructiveCanvasPresetConfirmationFlow() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        #expect(model.canvasPreset == .preset2K)
        #expect(model.pendingCanvasPresetChange == nil)

        model.markDocumentDirty()
        #expect(model.hasUnsavedChanges)

        // Requesting the already-active preset is a safe no-op
        model.requestCanvasPresetChange(.preset2K)
        #expect(model.pendingCanvasPresetChange == nil)
        #expect(model.hasUnsavedChanges)

        // Requesting a different preset stages it without mutating active canvas or clearing dirty state
        model.requestCanvasPresetChange(.preset4K)
        #expect(model.pendingCanvasPresetChange == .preset4K)
        #expect(model.canvasPreset == .preset2K)
        #expect(model.hasUnsavedChanges)

        // Cancelling keeps active preset and unsaved state untouched
        model.cancelPendingCanvasPresetChange()
        #expect(model.pendingCanvasPresetChange == nil)
        #expect(model.canvasPreset == .preset2K)
        #expect(model.hasUnsavedChanges)

        // Confirming with nothing staged returns false and leaves state untouched
        #expect(!model.confirmPendingCanvasPresetChange())
        #expect(model.canvasPreset == .preset2K)
        #expect(model.hasUnsavedChanges)

        // Staging and confirming routes cleanly through createNewDocument
        model.requestCanvasPresetChange(.a4Landscape)
        #expect(model.pendingCanvasPresetChange == .a4Landscape)
        #expect(model.confirmPendingCanvasPresetChange())
        #expect(model.pendingCanvasPresetChange == nil)
        #expect(model.canvasPreset == .a4Landscape)
        #expect(!model.hasUnsavedChanges)
        #expect(model.currentDocumentURL == nil)

        // Simulate macOS SwiftUI .alert(isPresented:presenting:) dismissal order:
        // isPresented becomes false (clearing pendingCanvasPresetChange) BEFORE the button action runs.
        model.markDocumentDirty()
        model.requestCanvasPresetChange(.preset4K)
        let capturedPresented = model.pendingCanvasPresetChange
        #expect(capturedPresented == .preset4K)
        model.cancelPendingCanvasPresetChange()
        #expect(model.pendingCanvasPresetChange == nil)
        #expect(model.canvasPreset == .a4Landscape)
        #expect(model.hasUnsavedChanges)

        if let requested = capturedPresented {
            #expect(model.confirmCanvasPresetChange(to: requested))
        }
        #expect(model.canvasPreset == .preset4K)
        #expect(model.pendingCanvasPresetChange == nil)
        #expect(!model.hasUnsavedChanges)
        #expect(model.currentDocumentURL == nil)

        // Confirming the already-active preset is a non-destructive no-op
        model.markDocumentDirty()
        #expect(!model.confirmCanvasPresetChange(to: .preset4K))
        #expect(model.hasUnsavedChanges)
    }

    @Test("Brush slider updates debounce UserDefaults writes and flush cleanly on termination")
    func debouncedToolMemoryPersistenceAndCleanTerminationFlush() async throws {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel(
            toolMemoryDebounceInterval: .milliseconds(45)
        )
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Rapid slider drag ticks must NOT synchronously write JSON to UserDefaults
        model.selectTool(.watercolorRound)
        for tick in 0..<15 {
            model.brushSize = 40.0 + Float(tick) * 4.0
            model.brushWater = 0.40 + Float(tick) * 0.02
            model.brushLoad = 0.50 + Float(tick) * 0.015
        }
        #expect(defaults.data(forKey: StudioModel.toolMemoriesDefaultsKey) == nil)

        // After the debounce interval elapses, a single coalesced snapshot is persisted.
        // Bounded polling avoids fixed-sleep flakes when CI/local hosts are under load.
        let persisted = try await waitUntil(timeout: .seconds(10), pollInterval: .milliseconds(20)) {
            defaults.data(forKey: StudioModel.toolMemoriesDefaultsKey) != nil
        }
        #expect(persisted, "Expected debounced tool memory snapshot to persist within 10 s")
        #expect(defaults.data(forKey: StudioModel.toolMemoriesDefaultsKey) != nil)

        let reloadedAfterDebounce = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: RecentDocumentsStore(defaults: defaults, storageKey: "test.debounce.r1", requireExistingFiles: false),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir),
            systemRecentDocumentRecorder: { _ in }
        )
        #expect(abs(reloadedAfterDebounce.brushSize - 96.0) < 1e-4)
        #expect(abs(reloadedAfterDebounce.brushWater - 0.68) < 1e-4)
        #expect(abs(reloadedAfterDebounce.brushLoad - 0.71) < 1e-4)

        // With a long debounce interval, prepareForCleanTermination() flushes synchronously
        let (longDebounceModel, defaults2, suite2, tempDir2) = makeIsolatedModel(
            toolMemoryDebounceInterval: .seconds(10)
        )
        defer {
            defaults2.removePersistentDomain(forName: suite2)
            try? FileManager.default.removeItem(at: tempDir2)
        }

        longDebounceModel.selectTool(.watercolorRound)
        longDebounceModel.brushSize = 114.0
        longDebounceModel.brushDynamics = BrushDynamicsModel(opacity: 0.62, flow: 0.58, granulationBoost: 0.35, spacingScale: 1.15, jitter: 0.12)
        #expect(defaults2.data(forKey: StudioModel.toolMemoriesDefaultsKey) == nil)

        longDebounceModel.prepareForCleanTermination()
        #expect(defaults2.data(forKey: StudioModel.toolMemoriesDefaultsKey) != nil)

        let reloadedAfterTermination = StudioModel(
            userDefaults: defaults2,
            recentDocumentsStore: RecentDocumentsStore(defaults: defaults2, storageKey: "test.debounce.r2", requireExistingFiles: false),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir2),
            systemRecentDocumentRecorder: { _ in }
        )
        #expect(abs(reloadedAfterTermination.brushSize - 114.0) < 1e-4)
        #expect(abs(reloadedAfterTermination.brushDynamics.opacity - 0.62) < 1e-4)
    }

    @Test("AutosaveManager keys recovery snapshots per document and still detects legacy recovery.avpp")
    func autosavePerDocumentKeyingAndLegacyDetection() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-autosave-perdoc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let docA = URL(fileURLWithPath: "/tmp/studio-obra-a.avpp")
        let docB = URL(fileURLWithPath: "/tmp/studio-obra-b.avpp")

        let keyA1 = AutosaveManager.documentKey(for: docA)
        let keyA2 = AutosaveManager.documentKey(for: docA)
        let keyB = AutosaveManager.documentKey(for: docB)
        #expect(keyA1 == keyA2)
        #expect(keyA1 != keyB)
        #expect(keyA1.hasPrefix("doc-"))

        let autosave = AutosaveManager(recoveryDirectory: tempDir)
        autosave.bindToDocument(url: docA)
        let urlA = autosave.recoveryFileURL
        #expect(urlA.lastPathComponent == "recovery-\(keyA1).avpp")
        #expect(autosave.writeRecoveryAtomically { path in
            FileManager.default.createFile(atPath: path, contents: Data("payload-a".utf8))
        })

        autosave.bindToDocument(url: docB)
        let urlB = autosave.recoveryFileURL
        #expect(urlB.lastPathComponent == "recovery-\(keyB).avpp")
        #expect(urlA != urlB)
        #expect(autosave.writeRecoveryAtomically { path in
            FileManager.default.createFile(atPath: path, contents: Data("payload-b".utf8))
        })

        // Both per-document recovery snapshots coexist without overwriting each other
        let snapshots = autosave.allRecoverableSnapshotURLs()
        #expect(snapshots.count == 2)
        #expect(Set(snapshots.map(\.lastPathComponent)) == Set([urlA.lastPathComponent, urlB.lastPathComponent]))

        // Clearing active recovery removes only doc B, leaving doc A intact
        autosave.clearRecovery()
        #expect(!autosave.hasCurrentDocumentRecoverySnapshot)
        #expect(autosave.hasRecoverySnapshot)
        #expect(autosave.allRecoverableSnapshotURLs().map(\.lastPathComponent) == [urlA.lastPathComponent])

        // Legacy single-file recovery.avpp in a clean directory is still detected and removable
        let legacyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-autosave-legacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: legacyDir) }
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)

        let legacyAutosave = AutosaveManager(recoveryDirectory: legacyDir)
        let legacyURL = legacyAutosave.legacyRecoveryFileURL
        #expect(FileManager.default.createFile(atPath: legacyURL.path, contents: Data("legacy-v1".utf8)))
        #expect(legacyAutosave.hasRecoverySnapshot)
        #expect(legacyAutosave.activeRecoverySnapshotURL?.lastPathComponent == AutosaveManager.recoveryFilename)
        #expect(legacyAutosave.recoveryTimestamp != nil)

        legacyAutosave.clearSnapshot(at: legacyURL)
        #expect(!legacyAutosave.hasRecoverySnapshot)
    }

    @Test("Custom pigment display name uses explicit hasUserAssignedName flag instead of Spanish literal checks")
    func customPigmentExplicitFlagWithoutSpanishLiterals() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Draft name starts empty rather than pre-filled with a Spanish sentinel
        #expect(model.customPigmentNameDraft.isEmpty)

        // Unnamed custom pigment uses short fallback regardless of display text language
        let unnamedSlot14 = PigmentMetadata(
            id: 14,
            name: "Custom Tone 1",
            code: "P1",
            previewR: 0.4,
            previewG: 0.2,
            previewB: 0.6,
            granulation: 0.2,
            staining: 0.5,
            transparency: 0.85,
            isCustom: true,
            customOpacity: .transparent,
            hasUserAssignedName: false
        )
        let unnamedSlot15 = PigmentMetadata(
            id: 15,
            name: "Tono personal 2",
            code: "P2",
            previewR: 0.7,
            previewG: 0.3,
            previewB: 0.2,
            granulation: 0.2,
            staining: 0.5,
            transparency: 0.5,
            isCustom: true,
            customOpacity: .semiOpaque,
            hasUserAssignedName: false
        )
        #expect(unnamedSlot14.shortDisplayName == StudioL10n.string("Mío 1"))
        #expect(unnamedSlot15.shortDisplayName == StudioL10n.string("Mío 2"))

        // User-assigned name literally named "Tono personal" is respected instead of being rejected by a magic literal check
        let explicitlyNamedSpanish = PigmentMetadata(
            id: 14,
            name: "Tono personal",
            code: "P1",
            previewR: 0.2,
            previewG: 0.5,
            previewB: 0.4,
            granulation: 0.2,
            staining: 0.5,
            transparency: 0.8,
            isCustom: true,
            customOpacity: .transparent,
            hasUserAssignedName: true
        )
        #expect(explicitlyNamedSpanish.shortDisplayName == "Tono pers…")

        let shortExplicit = PigmentMetadata(
            id: 15,
            name: "Índigo",
            code: "P2",
            previewR: 0.1,
            previewG: 0.2,
            previewB: 0.4,
            granulation: 0.2,
            staining: 0.5,
            transparency: 0.8,
            isCustom: true,
            customOpacity: .transparent,
            hasUserAssignedName: true
        )
        #expect(shortExplicit.shortDisplayName == "Índigo")
    }

    @Test("Escape dismisses active floating studio overlays in priority order including Brush Dynamics")
    func escapeDismissesOverlaysInPriorityOrder() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        model.isPaletteOpen = true
        model.isBrushGalleryOpen = true
        model.isBrushDynamicsPopoverOpen = true
        model.openRadialMenu(at: CGPoint(x: 400, y: 300), in: CGSize(width: 1200, height: 800))

        #expect(model.dismissActiveOverlayOnEscape())
        #expect(!model.radialMenu.isOpen)
        #expect(model.isBrushDynamicsPopoverOpen)

        #expect(model.dismissActiveOverlayOnEscape())
        #expect(!model.isBrushDynamicsPopoverOpen)
        #expect(model.isBrushGalleryOpen)

        #expect(model.dismissActiveOverlayOnEscape())
        #expect(!model.isBrushGalleryOpen)
        #expect(model.isPaletteOpen)

        #expect(model.dismissActiveOverlayOnEscape())
        #expect(!model.isPaletteOpen)

        // Clean defaults show the first-launch welcome card; Escape closes it last.
        #expect(model.isWelcomeVisible)
        #expect(model.dismissActiveOverlayOnEscape())
        #expect(!model.isWelcomeVisible)

        #expect(!model.dismissActiveOverlayOnEscape())
    }

    @Test("Welcome card shows on first launch only and can be reopened from Help")
    func welcomeCardFirstLaunchPersistence() {
        let suiteName = "avpp.tests.welcome.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = ChromeState(userDefaults: defaults)
        #expect(first.isWelcomeVisible)
        first.dismissWelcome()
        #expect(!first.isWelcomeVisible)

        let relaunch = ChromeState(userDefaults: defaults)
        #expect(!relaunch.isWelcomeVisible)
        #expect(!relaunch.hasOpenTransientPopover)
        relaunch.showWelcome()
        #expect(relaunch.isWelcomeVisible)
        #expect(relaunch.hasOpenTransientPopover)
    }

    @Test("ChromeState.hasOpenTransientPopover includes isWelcomeVisible and all transient studio popovers")
    func transientPopoverIncludesWelcomeOverlay() {
        let suiteName = "avpp.tests.transient.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let chrome = ChromeState(userDefaults: defaults)
        #expect(chrome.isWelcomeVisible)
        #expect(chrome.hasOpenTransientPopover)

        chrome.dismissWelcome()
        #expect(!chrome.isWelcomeVisible)
        #expect(!chrome.hasOpenTransientPopover)

        chrome.isLayersPopoverOpen = true
        #expect(chrome.hasOpenTransientPopover)
        chrome.isLayersPopoverOpen = false
        #expect(!chrome.hasOpenTransientPopover)

        chrome.isBrushDynamicsPopoverOpen = true
        #expect(chrome.hasOpenTransientPopover)
        chrome.isBrushDynamicsPopoverOpen = false
        #expect(!chrome.hasOpenTransientPopover)

        chrome.showWelcome()
        #expect(chrome.hasOpenTransientPopover)
    }

    @Test("ExportFormatChoice exposes truthful colorProfileLabel and effectiveExportSize across all formats")
    func exportFormatMetadataAndEffectiveExportSize() {
        #expect(ExportFormatChoice.allCases.count == 8)

        let expectedProfiles: [(ExportFormatChoice, String)] = [
            (.png8DisplayP3, "Display P3"),
            (.png16DisplayP3, "Display P3"),
            (.png8Srgb, "sRGB"),
            (.jpegDisplayP3, "Display P3"),
            (.jpegSrgb, "sRGB"),
            (.openRasterLayers, "sRGB"),
            (.photoshopLayers, "sRGB"),
            (.timelapseMovie, "H.264 · Rec. 709"),
        ]
        for (format, expectedProfile) in expectedProfiles {
            #expect(format.colorProfileLabel == expectedProfile)
        }

        let a4Canvas = CGSize(width: 2496, height: 3520)
        for imageFormat in [
            ExportFormatChoice.png8DisplayP3,
            .png16DisplayP3,
            .png8Srgb,
            .jpegDisplayP3,
            .jpegSrgb,
            .openRasterLayers,
            .photoshopLayers,
        ] {
            #expect(imageFormat.effectiveExportSize(for: a4Canvas) == a4Canvas)
        }

        // Time-lapse scales large canvases down to <= 1920 and snaps both sides to even integers for H.264.
        let movieA4 = ExportFormatChoice.timelapseMovie.effectiveExportSize(for: a4Canvas)
        #expect(movieA4.width == 1360)
        #expect(movieA4.height == 1920)
        #expect(Int(movieA4.width) % 2 == 0 && Int(movieA4.height) % 2 == 0)
        #expect(max(movieA4.width, movieA4.height) <= 1920)

        let movie2K = ExportFormatChoice.timelapseMovie.effectiveExportSize(for: CGSize(width: 2048, height: 2048))
        #expect(movie2K == CGSize(width: 1920, height: 1920))

        let movieOddSmall = ExportFormatChoice.timelapseMovie.effectiveExportSize(for: CGSize(width: 1281, height: 1001))
        #expect(movieOddSmall == CGSize(width: 1280, height: 1000))
        #expect(Int(movieOddSmall.width) % 2 == 0 && Int(movieOddSmall.height) % 2 == 0)
    }

    @Test("Custom canvas preset confirmation flow and invalid custom dimension rejection preserve document state")
    func customCanvasPresetConfirmationAndInvalidRejection() {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Stage custom preset change without mutating active preset or dirty state.
        model.markDocumentDirty()
        #expect(model.hasUnsavedChanges)
        let custom1280x1920 = CanvasPresetChoice.custom(width: 1280, height: 1920)
        model.requestCanvasPresetChange(custom1280x1920)
        #expect(model.pendingCanvasPresetChange == custom1280x1920)
        #expect(model.canvasPreset == .preset2K)
        #expect(model.hasUnsavedChanges)

        // Confirm pending custom preset change -> applies new dimensions and clears dirty state.
        #expect(model.confirmPendingCanvasPresetChange())
        #expect(model.pendingCanvasPresetChange == nil)
        #expect(model.canvasPreset == custom1280x1920)
        #expect(model.cachedCanvasSize == CGSize(width: 1280, height: 1920))
        #expect(!model.hasUnsavedChanges)

        // Explicit confirmCanvasPresetChange with snapping (1000x1000 -> 1024x1024).
        #expect(model.confirmCanvasPresetChange(to: .custom(width: 1000, height: 1000)))
        #expect(model.canvasPreset == .custom(width: 1024, height: 1024))
        #expect(model.cachedCanvasSize == CGSize(width: 1024, height: 1024))

        // Invalid custom dimensions must fail non-destructively, raise pendingErrorAlert, and preserve active document.
        model.markDocumentDirty()
        model.setSupport(kind: .warmCream, warmth: 0.72)
        let activePresetBefore = model.canvasPreset
        let activeSizeBefore = model.cachedCanvasSize

        for invalid in [
            CanvasPresetChoice.custom(width: 8192, height: 8192), // exceeds 4096 tile budget
            CanvasPresetChoice.custom(width: 0, height: 512),
            CanvasPresetChoice.custom(width: -128, height: 1024),
        ] {
            model.dismissErrorAlert()
            #expect(!model.createNewDocument(preset: invalid, support: .hotPress, warmth: 0.25))
            #expect(model.pendingErrorAlert != nil)
            #expect(model.canvasPreset == activePresetBefore)
            #expect(model.cachedCanvasSize == activeSizeBefore)
            #expect(model.supportKind == .warmCream)
            #expect(abs(model.supportWarmth - 0.72) < 1e-4)
            #expect(model.hasUnsavedChanges)
        }
    }
}
