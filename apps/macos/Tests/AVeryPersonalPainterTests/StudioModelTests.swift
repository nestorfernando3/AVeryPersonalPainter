import Foundation
import Testing
@testable import AVeryPersonalPainterCore

@Suite("StudioModel Memory, Dirty State, Pressure Spline & Autosave")
@MainActor
struct StudioModelTests {
    private func makeIsolatedModel() -> (StudioModel, UserDefaults, String, URL) {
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
            autosaveManager: autosave
        )
        return (model, defaults, suiteName, tempDir)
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
        #expect(model.documentDisplayTitle == "Obra sin título")

        // Marking dirty notifies window metadata
        model.markDocumentDirty()
        #expect(model.hasUnsavedChanges)
        #expect(metadataEvents.last?.0 == "Obra sin título")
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

    @Test("All 18 curated studio instruments map cleanly across 3 categories with valid physical defaults")
    func all18BrushCatalogInvariants() {
        #expect(ToolChoice.allCases.count == 18)
        #expect(ToolCategoryChoice.allCases.count == 3)
        #expect(ToolChoice.watercolorTools.count == 10)
        #expect(ToolChoice.gouacheInkTools.count == 3)
        #expect(ToolChoice.dryMediaTools.count == 5)
        #expect(ToolChoice.favoriteStudioTools.count == 6)

        let combined = ToolChoice.watercolorTools + ToolChoice.gouacheInkTools + ToolChoice.dryMediaTools
        #expect(combined.count == 18)
        #expect(Set(combined).count == 18)

        let rawValues = Set(ToolChoice.allCases.map(\.rawValue))
        #expect(rawValues == Set(0..<18))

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
}
