import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AVeryPersonalPainterCore

@Suite("Custom Pigment FFI Sync, Background Lease Error Propagation & Safe Reference CGColor (BL-015)")
@MainActor
struct CustomPigmentAndLeaseTests {
    private func makeIsolatedModel(
        bridge: EngineBridge = EngineBridge()
    ) -> (StudioModel, UserDefaults, String, URL) {
        let suiteName = "org.averypersonalpainter.tests.bl015.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-bl015-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let recents = RecentDocumentsStore(
            defaults: defaults,
            storageKey: "test.bl015.recents",
            requireExistingFiles: false
        )
        let autosave = AutosaveManager(recoveryDirectory: tempDir)
        let model = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: recents,
            autosaveManager: autosave,
            systemRecentDocumentRecorder: { _ in },
            engineBridge: bridge
        )
        return (model, defaults, suiteName, tempDir)
    }

    private func writeTestPNG(to url: URL, width: Int = 16, height: Int = 16) throws {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            rgba[i] = 200
            rgba[i + 1] = 60
            rgba[i + 2] = 45
            rgba[i + 3] = 255
        }
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: p3,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
              let image = ctx.makeImage(),
              let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            Issue.record("Failed to generate PNG fixture")
            return
        }
        CGImageDestinationAddImage(dst, image, nil)
        try #require(CGImageDestinationFinalize(dst))
    }

    @Test("Custom pigments (slots 14–15) sync after .avpp load, clear on createNewDocument, and re-apply on recreateGraphicsEngine")
    func customPigmentsSyncAcrossLoadNewDocumentAndEngineRecreation() async throws {
        // 1. Session A defines custom pigments in slots 14 and 15 and saves to `.avpp`.
        let bridgeA = EngineBridge()
        defer { bridgeA.shutdown() }
        if case .failure(let error) = await bridgeA.attachHeadlessAsync(canvasPreset: .preset2K) {
            Issue.record("Headless init A failed: \(error)")
            return
        }
        let (modelA, defaultsA, suiteA, tempDirA) = makeIsolatedModel(bridge: bridgeA)
        defer {
            modelA.prepareForCleanTermination()
            defaultsA.removePersistentDomain(forName: suiteA)
            try? FileManager.default.removeItem(at: tempDirA)
        }

        modelA.defineCustomPigment(
            slot: 14,
            displayP3Red: 0.14,
            green: 0.30,
            blue: 0.74,
            opacity: .transparent,
            name: "Añil Marino"
        )
        modelA.defineCustomPigment(
            slot: 15,
            displayP3Red: 0.86,
            green: 0.54,
            blue: 0.18,
            opacity: .opaque,
            name: "Ocre Caribe"
        )
        #expect(modelA.customPigments.count == 2)

        let avppURL = tempDirA.appendingPathComponent("custom-pigments-roundtrip.avpp")
        if case .failure(let error) = await modelA.saveDocumentAsync(to: avppURL) {
            Issue.record("Save A failed: \(error)")
            return
        }

        // 2. Session B loads the saved `.avpp`: `customPigments` must mirror both slots 14 and 15.
        let bridgeB = EngineBridge()
        defer { bridgeB.shutdown() }
        if case .failure(let error) = await bridgeB.attachHeadlessAsync(canvasPreset: .preset2K) {
            Issue.record("Headless init B failed: \(error)")
            return
        }
        let (modelB, defaultsB, suiteB, tempDirB) = makeIsolatedModel(bridge: bridgeB)
        defer {
            modelB.prepareForCleanTermination()
            defaultsB.removePersistentDomain(forName: suiteB)
            try? FileManager.default.removeItem(at: tempDirB)
        }
        #expect(modelB.customPigments.isEmpty)

        if case .failure(let error) = await modelB.loadDocumentAsync(from: avppURL) {
            Issue.record("Load B failed: \(error)")
            return
        }

        let loaded14 = try #require(modelB.customPigments[14])
        #expect(loaded14.name == "Añil Marino")
        #expect(loaded14.customOpacity == .transparent)
        #expect(abs(loaded14.previewR - 0.14) < 0.02)
        #expect(abs(loaded14.previewG - 0.30) < 0.02)
        #expect(abs(loaded14.previewB - 0.74) < 0.02)

        let loaded15 = try #require(modelB.customPigments[15])
        #expect(loaded15.name == "Ocre Caribe")
        #expect(loaded15.customOpacity == .opaque)
        #expect(abs(loaded15.previewR - 0.86) < 0.02)
        #expect(abs(loaded15.previewG - 0.54) < 0.02)
        #expect(abs(loaded15.previewB - 0.18) < 0.02)

        // 3. Recreating the graphics engine must re-apply active custom pigments into the new Rust engine.
        let recreateOutcome = modelB.recreateGraphicsEngine()
        if case .failure(let error) = recreateOutcome {
            Issue.record("recreateGraphicsEngine failed: \(error)")
            return
        }
        let afterRecreateURL = tempDirB.appendingPathComponent("after-recreate.avpp")
        if case .failure(let error) = await modelB.saveDocumentAsync(to: afterRecreateURL) {
            Issue.record("Save after recreate failed: \(error)")
            return
        }

        // Verify persisted `.avpp` after engine recreation still carries both custom pigments.
        let bridgeC = EngineBridge()
        defer { bridgeC.shutdown() }
        if case .failure(let error) = await bridgeC.attachHeadlessAsync(canvasPreset: .preset2K) {
            Issue.record("Headless init C failed: \(error)")
            return
        }
        let (modelC, defaultsC, suiteC, tempDirC) = makeIsolatedModel(bridge: bridgeC)
        defer {
            modelC.prepareForCleanTermination()
            defaultsC.removePersistentDomain(forName: suiteC)
            try? FileManager.default.removeItem(at: tempDirC)
        }
        if case .failure(let error) = await modelC.loadDocumentAsync(from: afterRecreateURL) {
            Issue.record("Load C failed: \(error)")
            return
        }
        #expect(modelC.customPigments[14]?.name == "Añil Marino")
        #expect(modelC.customPigments[15]?.name == "Ocre Caribe")

        // 4. `createNewDocument` must clear `customPigments` in StudioModel to match Rust's reset.
        modelA.createNewDocument(preset: .preset2K, support: .coldPress, warmth: 0.35)
        #expect(modelA.customPigments.isEmpty)
    }

    @Test("Physical sampling when engine is unattached or leased fails cleanly without overwriting recipe or emitting fake toast")
    func sampleCanvasPhysicalWhileUnattachedOrLeasedDoesNotOverwriteRecipe() async throws {
        // Case A: unattached engine (`activeHandle == nil`)
        let (unattachedModel, defaultsU, suiteU, tempDirU) = makeIsolatedModel()
        defer {
            unattachedModel.prepareForCleanTermination()
            defaultsU.removePersistentDomain(forName: suiteU)
            try? FileManager.default.removeItem(at: tempDirU)
        }

        var redSlots = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        redSlots[5] = 1.0 // Pyrrol Red
        let expectedRecipe = PigmentRecipeModel(slots: redSlots, water: 0.77, load: 0.83)
        unattachedModel.selectTool(.graphite2B)
        unattachedModel.applyRecipe(expectedRecipe)
        let recipeBeforeUnattachedSample = unattachedModel.activeRecipe
        unattachedModel.toast = nil

        let unattachedResult = unattachedModel.sampleCanvasPhysical(canvasPoint: CGPoint(x: 240, y: 240))

        #expect(unattachedResult == nil)
        #expect(unattachedModel.activeRecipe == recipeBeforeUnattachedSample)
        #expect(unattachedModel.selectedTool == .graphite2B)
        #expect(!unattachedModel.hasCustomSampledSwatch)
        #expect(unattachedModel.toast?.message == StudioL10n.string("Muestreo físico no disponible"))

        // Case B: live attached engine currently leased to background I/O (`isPerformingBackgroundIO == true`)
        let bridge = EngineBridge()
        defer { bridge.shutdown() }
        if case .failure(let error) = await bridge.attachHeadlessAsync(canvasPreset: .preset2K) {
            Issue.record("Headless init failed: \(error)")
            return
        }
        let (leasedModel, defaultsL, suiteL, tempDirL) = makeIsolatedModel(bridge: bridge)
        defer {
            leasedModel.prepareForCleanTermination()
            defaultsL.removePersistentDomain(forName: suiteL)
            try? FileManager.default.removeItem(at: tempDirL)
        }

        leasedModel.wetEntireSupport(amount: 0.9)
        leasedModel.applyRecipe(expectedRecipe)
        leasedModel.toast = nil

        // `applyRecipe` stores the engine's exact painted color; a failed sample must leave it untouched.
        let swatchFlagBeforeLeasedSample = leasedModel.hasCustomSampledSwatch
        let swatchBeforeLeasedSample = leasedModel.activeRecipeSwatchColor
        let prevOnBackgroundIOChanged = bridge.onBackgroundIOChanged
        var didEnterLease = false
        bridge.onBackgroundIOChanged = { isActive in
            prevOnBackgroundIOChanged?(isActive)
            guard isActive else { return }
            didEnterLease = true
            #expect(bridge.isPerformingBackgroundIO)
            leasedModel.sampleCanvasPhysical(canvasPoint: CGPoint(x: 512, y: 512))
            #expect(leasedModel.activeRecipe == expectedRecipe)
            #expect(leasedModel.hasCustomSampledSwatch == swatchFlagBeforeLeasedSample)
            #expect(leasedModel.activeRecipeSwatchColor == swatchBeforeLeasedSample)
            #expect(leasedModel.toast?.message.contains("Muestreo físico seco") != true)
        }
        defer { bridge.onBackgroundIOChanged = prevOnBackgroundIOChanged }

        _ = await bridge.dryInstantlyAsync()
        #expect(didEnterLease, "Expected background dry lease to enter onBackgroundIOChanged(true)")
    }

    @Test("dryInstantly during active background I/O (with wetTiles <= 48) preserves paperHumidity and avoids fake success toast")
    func dryInstantlyWhileLeasedDoesNotResetHumidityOrShowFakeSuccess() async throws {
        let bridge = EngineBridge()
        defer { bridge.shutdown() }
        if case .failure(let error) = await bridge.attachHeadlessAsync(canvasPreset: .preset2K) {
            Issue.record("Headless init failed: \(error)")
            return
        }

        let (model, defaults, suite, tempDir) = makeIsolatedModel(bridge: bridge)
        defer {
            model.prepareForCleanTermination()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Case A: active exclusive file operation while wetTiles == 0 (<= 48).
        model.createNewDocument(preset: .preset2K, support: .coldPress, warmth: 0.35)
        model.paperHumidity = 0.72
        model.hasUnsavedChanges = false
        model.toast = nil

        var toastImmediatelyAfterDry: StudioToast?
        var dirtyImmediatelyAfterDry: Bool?
        _ = await model.documentController.performExclusiveEngineOperation(kind: .saving) {
            model.dryInstantly()
            toastImmediatelyAfterDry = model.toast
            dirtyImmediatelyAfterDry = model.hasUnsavedChanges
            return .success(())
        }

        #expect(abs(model.paperHumidity - 0.72) < 1e-5)
        #expect(dirtyImmediatelyAfterDry == false)
        #expect(toastImmediatelyAfterDry?.message != StudioL10n.string("Secado físico completado"))

        // Case B: live EngineBridge background lease (`isPerformingBackgroundIO == true`) with wetTiles == 0.
        model.paperHumidity = 0.64
        model.hasUnsavedChanges = false
        model.toast = nil
        let avppURL = tempDir.appendingPathComponent("lease-check.avpp")
        let prevOnBackgroundIOChanged = bridge.onBackgroundIOChanged
        var didEnterSaveLease = false
        bridge.onBackgroundIOChanged = { isActive in
            prevOnBackgroundIOChanged?(isActive)
            guard isActive else { return }
            didEnterSaveLease = true
            #expect(bridge.isPerformingBackgroundIO)
            model.dryInstantly()
            #expect(abs(model.paperHumidity - 0.64) < 1e-5)
            #expect(!model.hasUnsavedChanges)
            #expect(model.toast?.message != StudioL10n.string("Secado físico completado"))
        }
        defer { bridge.onBackgroundIOChanged = prevOnBackgroundIOChanged }

        _ = await bridge.saveAvppAsync(path: avppURL.path)
        #expect(didEnterSaveLease, "Expected background save lease to enter onBackgroundIOChanged(true)")
    }

    @Test("ReferenceImageModel renders Display P3 sampling bitmap cleanly without force-unwrapped CGColor")
    func referenceImageModelSafeDisplayP3Rendering() throws {
        let suiteName = "org.averypersonalpainter.tests.ref.bl015.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-ref-bl015-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        let pngURL = dir.appendingPathComponent("referencia.png")
        try writeTestPNG(to: pngURL)

        let refModel = ReferenceImageModel(userDefaults: defaults)
        #expect(refModel.loadReferenceImage(from: pngURL, persistBookmark: false))
        #expect(refModel.displayReferenceCGImage(for: .original) != nil)
        let sampled = try #require(refModel.sampleAverage5x5(atNormalized: CGPoint(x: 0.5, y: 0.5)))
        #expect(sampled.r > 0.65 && sampled.g < 0.35 && sampled.b < 0.30)

        // Verify source file contains zero `CGColor(...)!` force-unwraps.
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/AVeryPersonalPainterCore/ReferenceImageModel.swift")
        let sourceText = try String(contentsOf: sourceURL, encoding: .utf8)
        #expect(!sourceText.contains("CGColor(colorSpace: p3, components: [1.0, 1.0, 1.0, 1.0])!"))
    }
}
