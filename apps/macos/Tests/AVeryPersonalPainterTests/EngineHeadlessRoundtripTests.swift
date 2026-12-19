import AVFoundation
import CAvppEngine
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import AVeryPersonalPainterCore

@Suite("Headless Swift↔Rust Engine Integration & Roundtrip", .serialized)
@MainActor
struct EngineHeadlessRoundtripTests {
    // MARK: - Helpers

    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-swift-headless-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeHeadlessBridge(preset: CanvasPresetChoice = .preset2K) async throws -> EngineBridge {
        let bridge = EngineBridge()
        let result = await bridge.attachHeadlessAsync(canvasPreset: preset)
        switch result {
        case .success:
            break
        case .failure(let error):
            Issue.record("attachHeadlessAsync(\(preset)) failed: \(error.userFacingDiagnosticDetail)")
            throw error
        }
        #expect(bridge.isAttached)
        #expect(!bridge.isPerformingBackgroundIO)
        #expect(!bridge.isPoisoned)
        #expect(!bridge.isDeviceLost)
        #expect(bridge.lastGPUErrorMessage() == nil)
        return bridge
    }

    private func makeStrokeSample(
        x: Float,
        y: Float,
        pressure: Float,
        timeSec: Double,
        phase: StrokePhaseChoice
    ) -> StrokeSampleC {
        StrokeSampleC(
            x: x,
            y: y,
            pressure: pressure,
            altitude: Float.pi * 0.42,
            azimuth: 0.35,
            barrel_rotation: 0.0,
            time_sec: timeSec,
            phase: phase.ffiValue,
            pointer_kind: PointerKindChoice.pen.ffiValue,
            buttons_mask: phase == .up ? 0 : 1,
            _reserved: 0
        )
    }

    private func paintWetWatercolorStroke(
        on bridge: EngineBridge,
        from start: CGPoint,
        to end: CGPoint,
        steps: Int = 16,
        pressure: Float = 0.80,
        startTime: Double = 1.0,
        simFramesAfter: Int = 10
    ) async {
        let count = max(steps, 2)
        let mid = count / 2

        for i in 0...count {
            let t = Float(i) / Float(count)
            let x = Float(start.x) + (Float(end.x) - Float(start.x)) * t
            let y = Float(start.y) + (Float(end.y) - Float(start.y)) * t
            let phase: StrokePhaseChoice = if i == 0 {
                .down
            } else if i == count {
                .up
            } else {
                .move
            }
            let sample = makeStrokeSample(
                x: x,
                y: y,
                pressure: phase == .up ? 0.0 : pressure,
                timeSec: startTime + Double(i) * 0.008,
                phase: phase
            )
            bridge.enqueueStrokeSample(sample)
            if i == mid {
                #expect(bridge.tickAndRender(dtSec: 1.0 / 60.0))
                await Task.yield()
            }
        }

        for frame in 0..<max(simFramesAfter, 1) {
            #expect(bridge.tickAndRender(dtSec: 1.0 / 60.0))
            if frame % 4 == 3 {
                await Task.yield()
            }
        }
    }

    /// Samples canvas pigment after rinsing the brush to clean water so bare cotton paper
    /// unequivocally returns `isCleanWater == true` while painted pixels return their real
    /// physical pigment recipe (zero false positives from brush-recipe fallback).
    private func sampleCanvasUnbiased(
        on bridge: EngineBridge,
        x: Float,
        y: Float
    ) -> SampledRecipeResultModel {
        bridge.rinseBrush()
        return bridge.sampleCanvasPhysical(x: x, y: y)
    }

    private func waitForUndoReady(
        on bridge: EngineBridge,
        maxTicks: Int = 30
    ) async -> TelemetrySnapshot {
        for _ in 0..<maxTicks {
            #expect(bridge.tickAndRender(dtSec: 1.0 / 60.0))
            let telemetry = bridge.pollTelemetry()
            if telemetry.canUndo && telemetry.undoSteps >= 1 {
                return telemetry
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return bridge.pollTelemetry()
    }

    private func assertInvalidArgumentRecorded(context: String) {
        let rawStatus = engine_last_status()
        #expect(
            rawStatus == UInt32(AvppStatus_InvalidArgument.rawValue),
            "\(context): expected AvppStatus_InvalidArgument, got raw status \(rawStatus)"
        )
        #expect(
            EngineBridge.readLastStatus() == .invalidArgument,
            "\(context): expected EngineStatusCode.invalidArgument"
        )
        let message = EngineBridge.readLastErrorMessage().trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!message.isEmpty, "\(context): expected non-empty Rust error message")
    }

    // MARK: - 1. Paint → Simulate → Save .avpp → Load .avpp (Sync + Async Background I/O)

    @Test("Paint, simulate, save .avpp and reload roundtrip via both sync and async background I/O")
    func paintSimulateSaveLoadRoundtripSyncAndAsync() async throws {
        let tempDir = try makeTempDirectory(prefix: "roundtrip")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bridge = try await makeHeadlessBridge(preset: .preset2K)
        defer { bridge.shutdown() }

        // Blank paper at midpoint must sample as clean water with no wet paint.
        let blankSample = sampleCanvasUnbiased(on: bridge, x: 1024, y: 1024)
        #expect(!blankSample.exactWetSample)
        #expect(blankSample.recipe.isCleanWater)

        // Configure distinctive paper support, 2 layers, and wet watercolor brush.
        bridge.setSupport(kind: .rough, warmth: 0.58)
        bridge.renameLayer(at: 0, name: "Fondo Algodón")
        let addedLayerIndex = bridge.addLayer(name: "Veladura Cielo")
        #expect(addedLayerIndex == 1)
        #expect(bridge.layerCount() == 2)
        #expect(bridge.selectLayer(at: 1))
        bridge.setLayerOpacity(at: 1, opacity: 0.78)
        #expect(bridge.setLayerBlendMode(at: 1, mode: .multiplyGlaze))

        let ultramarineSlot = Int(AvppPigmentId_UltramarineBlue.rawValue)
        bridge.setTool(.watercolorRound)
        bridge.setPigmentIndex(UInt32(ultramarineSlot))
        bridge.setBrushSize(76.0)
        bridge.setBrushWater(0.76)
        bridge.setBrushLoad(0.88)

        await paintWetWatercolorStroke(
            on: bridge,
            from: CGPoint(x: 820, y: 1024),
            to: CGPoint(x: 1228, y: 1024),
            steps: 18,
            pressure: 0.84,
            startTime: 1.0,
            simFramesAfter: 12
        )

        let paintedTelemetry = bridge.pollTelemetry()
        #expect(paintedTelemetry.activeTiles > 0)
        #expect(paintedTelemetry.canvasWidth == 2048)
        #expect(paintedTelemetry.canvasHeight == 2048)

        let paintedLayer1 = try #require(bridge.layerInfo(at: 1))
        #expect(paintedLayer1.name == "Veladura Cielo")
        #expect(paintedLayer1.hasPaint)
        #expect(paintedLayer1.blendMode == .multiplyGlaze)
        #expect(abs(paintedLayer1.opacity - 0.78) < 0.02)

        let paintedSample = sampleCanvasUnbiased(on: bridge, x: 1024, y: 1024)
        #expect(paintedSample.exactWetSample)
        #expect(!paintedSample.recipe.isCleanWater)
        #expect(paintedSample.recipe.dominantSlot == ultramarineSlot)

        // --- Path A: Synchronous saveAvppWithResult → fresh engine loadAvppWithResult ---
        await Task.yield()
        let syncURL = tempDir.appendingPathComponent("sync_roundtrip.avpp")
        switch bridge.saveAvppWithResult(path: syncURL.path) {
        case .success:
            break
        case .failure(let error):
            Issue.record("Sync saveAvppWithResult failed: \(error.userFacingDiagnosticDetail)")
        }
        await Task.yield()

        let syncBytes = try Data(contentsOf: syncURL)
        #expect(syncBytes.count > 1024)
        #expect(Array(syncBytes.prefix(4)) == [0x50, 0x4B, 0x03, 0x04]) // ZIP local header "PK\x03\x04"

        // Load into a fresh headless engine initialized with a DIFFERENT preset to verify preset restoration.
        let syncReloaded = try await makeHeadlessBridge(preset: .a4Portrait)
        defer { syncReloaded.shutdown() }

        await Task.yield()
        switch syncReloaded.loadAvppWithResult(path: syncURL.path) {
        case .success:
            break
        case .failure(let error):
            Issue.record("Sync loadAvppWithResult failed: \(error.userFacingDiagnosticDetail)")
        }
        #expect(syncReloaded.tickAndRender(dtSec: 1.0 / 60.0))

        let syncTelemetry = syncReloaded.pollTelemetry()
        #expect(syncTelemetry.canvasWidth == 2048)
        #expect(syncTelemetry.canvasHeight == 2048)
        #expect(
            CanvasPresetChoice.matchingDimensions(
                width: syncTelemetry.canvasWidth,
                height: syncTelemetry.canvasHeight
            ) == .preset2K
        )
        #expect(syncReloaded.layerCount() == 2)
        #expect(syncReloaded.supportKind() == .rough)
        #expect(abs(syncReloaded.supportWarmth() - 0.58) < 0.02)

        let reloadedLayer0 = try #require(syncReloaded.layerInfo(at: 0))
        let reloadedLayer1 = try #require(syncReloaded.layerInfo(at: 1))
        #expect(reloadedLayer0.name == "Fondo Algodón")
        #expect(reloadedLayer1.name == "Veladura Cielo")
        #expect(reloadedLayer1.hasPaint)
        #expect(reloadedLayer1.blendMode == .multiplyGlaze)
        #expect(abs(reloadedLayer1.opacity - 0.78) < 0.02)

        let syncReloadedSample = sampleCanvasUnbiased(on: syncReloaded, x: 1024, y: 1024)
        #expect(!syncReloadedSample.recipe.isCleanWater)
        #expect(syncReloadedSample.recipe.dominantSlot == ultramarineSlot)

        // --- Path B: Async EngineFileIOActor saveAvppAsync + atomic recovery + loadAvppAsync ---
        let asyncURL = tempDir.appendingPathComponent("async_roundtrip.avpp")
        switch await bridge.saveAvppAsync(path: asyncURL.path) {
        case .success:
            break
        case .failure(let error):
            Issue.record("Async saveAvppAsync failed: \(error.userFacingDiagnosticDetail)")
        }
        #expect(!bridge.isPerformingBackgroundIO)

        let asyncBytes = try Data(contentsOf: asyncURL)
        #expect(asyncBytes.count > 1024)
        #expect(Array(asyncBytes.prefix(4)) == [0x50, 0x4B, 0x03, 0x04])

        // Also exercise the atomic autosave recovery pipeline off-main-thread.
        let recoveryDir = tempDir.appendingPathComponent("recovery", isDirectory: true)
        let recoveryTarget = recoveryDir.appendingPathComponent("autosave.avpp")
        let recoveryTemp = recoveryDir.appendingPathComponent("autosave.avpp.tmp")
        switch await bridge.writeRecoveryAtomicallyAsync(
            recoveryDirectory: recoveryDir,
            targetURL: recoveryTarget,
            tempURL: recoveryTemp
        ) {
        case .success:
            break
        case .failure(let error):
            Issue.record("writeRecoveryAtomicallyAsync failed: \(error.userFacingDiagnosticDetail)")
        }
        #expect(!bridge.isPerformingBackgroundIO)
        #expect(FileManager.default.fileExists(atPath: recoveryTarget.path))
        #expect(!FileManager.default.fileExists(atPath: recoveryTemp.path))

        let asyncReloaded = try await makeHeadlessBridge(preset: .a4Landscape)
        defer { asyncReloaded.shutdown() }

        switch await asyncReloaded.loadAvppAsync(path: recoveryTarget.path) {
        case .success:
            break
        case .failure(let error):
            Issue.record("Async loadAvppAsync failed: \(error.userFacingDiagnosticDetail)")
        }
        #expect(!asyncReloaded.isPerformingBackgroundIO)
        #expect(asyncReloaded.tickAndRender(dtSec: 1.0 / 60.0))

        let asyncTelemetry = asyncReloaded.pollTelemetry()
        #expect(asyncTelemetry.canvasWidth == 2048)
        #expect(asyncTelemetry.canvasHeight == 2048)
        #expect(asyncReloaded.layerCount() == 2)
        #expect(asyncReloaded.supportKind() == .rough)
        let asyncLayer1 = try #require(asyncReloaded.layerInfo(at: 1))
        #expect(asyncLayer1.name == "Veladura Cielo")
        #expect(asyncLayer1.hasPaint)

        let asyncReloadedSample = sampleCanvasUnbiased(on: asyncReloaded, x: 1024, y: 1024)
        #expect(!asyncReloadedSample.recipe.isCleanWater)
        #expect(asyncReloadedSample.recipe.dominantSlot == ultramarineSlot)
    }

    // MARK: - 2. Undo & Redo Roundtrip from Swift

    @Test("Undo and redo roundtrip restores canvas state and history telemetry cleanly")
    func undoRedoRoundtripFromSwift() async throws {
        let bridge = try await makeHeadlessBridge(preset: .preset2K)
        defer { bridge.shutdown() }

        let initialTelemetry = bridge.pollTelemetry()
        #expect(!initialTelemetry.canUndo)
        #expect(!initialTelemetry.canRedo)
        #expect(initialTelemetry.undoSteps == 0)

        let baselineSample = sampleCanvasUnbiased(on: bridge, x: 1024, y: 1024)
        #expect(!baselineSample.exactWetSample)
        #expect(baselineSample.recipe.isCleanWater)

        let phthaloSlot = Int(AvppPigmentId_PhthaloBlue.rawValue)
        bridge.setTool(.watercolorRound)
        bridge.setPigmentIndex(UInt32(phthaloSlot))
        bridge.setBrushSize(84.0)
        bridge.setBrushWater(0.72)
        bridge.setBrushLoad(0.92)

        await paintWetWatercolorStroke(
            on: bridge,
            from: CGPoint(x: 840, y: 1024),
            to: CGPoint(x: 1208, y: 1024),
            steps: 16,
            pressure: 0.85,
            startTime: 2.0,
            simFramesAfter: 8
        )

        let afterStrokeTelemetry = await waitForUndoReady(on: bridge)
        #expect(afterStrokeTelemetry.canUndo)
        #expect(afterStrokeTelemetry.undoSteps >= 1)
        #expect(!afterStrokeTelemetry.canRedo)

        let paintedLayer = try #require(bridge.layerInfo(at: 0))
        #expect(paintedLayer.hasPaint)

        let paintedSample = sampleCanvasUnbiased(on: bridge, x: 1024, y: 1024)
        #expect(paintedSample.exactWetSample)
        #expect(!paintedSample.recipe.isCleanWater)
        #expect(paintedSample.recipe.dominantSlot == phthaloSlot)

        // Undo stroke and verify clean blank paper restoration.
        #expect(bridge.undo())
        #expect(bridge.tickAndRender(dtSec: 1.0 / 60.0))

        let afterUndoTelemetry = bridge.pollTelemetry()
        #expect(afterUndoTelemetry.canRedo)
        #expect(afterUndoTelemetry.redoSteps >= 1)

        let undoneSample = sampleCanvasUnbiased(on: bridge, x: 1024, y: 1024)
        #expect(!undoneSample.exactWetSample)
        #expect(undoneSample.recipe.isCleanWater)

        // Redo stroke and verify Phthalo Blue pigment state returns cleanly.
        #expect(bridge.redo())
        #expect(bridge.tickAndRender(dtSec: 1.0 / 60.0))

        let afterRedoTelemetry = bridge.pollTelemetry()
        #expect(afterRedoTelemetry.canUndo)
        #expect(!afterRedoTelemetry.canRedo)
        #expect(afterRedoTelemetry.redoSteps == 0)

        let redoneLayer = try #require(bridge.layerInfo(at: 0))
        #expect(redoneLayer.hasPaint)

        let redoneSample = sampleCanvasUnbiased(on: bridge, x: 1024, y: 1024)
        #expect(redoneSample.exactWetSample)
        #expect(!redoneSample.recipe.isCleanWater)
        #expect(redoneSample.recipe.dominantSlot == phthaloSlot)

        // Exhaust undo history and confirm extra undo returns false cleanly without error or poisoning.
        while bridge.undo() {}
        #expect(!bridge.undo())
        #expect(EngineBridge.readLastStatus() == .ok)
        #expect(!bridge.isPoisoned)
        #expect(!bridge.isDeviceLost)
    }

    // MARK: - 3. Corrupt & Truncated .avpp Transactional Load from Swift

    @Test("Truncated and corrupt .avpp loads return typed EngineError and preserve live engine state intact")
    func corruptAvppTransactionalLoadPreservesEngine() async throws {
        let tempDir = try makeTempDirectory(prefix: "corrupt")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bridge = try await makeHeadlessBridge(preset: .preset2K)
        defer { bridge.shutdown() }

        // Build a non-trivial 2-layer painted document.
        let added = bridge.addLayer(name: "Capa Protegida")
        #expect(added == 1)
        #expect(bridge.selectLayer(at: 1))

        let alizarinSlot = Int(AvppPigmentId_AlizarinCrimson.rawValue)
        bridge.setTool(.watercolorRound)
        bridge.setPigmentIndex(UInt32(alizarinSlot))
        bridge.setBrushSize(80.0)
        bridge.setBrushWater(0.74)
        bridge.setBrushLoad(0.90)

        await paintWetWatercolorStroke(
            on: bridge,
            from: CGPoint(x: 840, y: 1024),
            to: CGPoint(x: 1208, y: 1024),
            steps: 16,
            pressure: 0.85,
            startTime: 3.0,
            simFramesAfter: 10
        )

        let paintedBefore = sampleCanvasUnbiased(on: bridge, x: 1024, y: 1024)
        #expect(paintedBefore.exactWetSample)
        #expect(paintedBefore.recipe.dominantSlot == alizarinSlot)

        // Create a valid archive, then slice a truncated archive and write a random corrupt file.
        let validURL = tempDir.appendingPathComponent("valid_source.avpp")
        #expect(bridge.saveAvpp(path: validURL.path))
        let validData = try Data(contentsOf: validURL)
        #expect(validData.count > 256)

        let truncatedURL = tempDir.appendingPathComponent("truncated.avpp")
        try validData.prefix(64).write(to: truncatedURL)

        let garbageURL = tempDir.appendingPathComponent("garbage.avpp")
        try Data("NOT_A_VALID_AVPP_ARCHIVE_0123456789".utf8).write(to: garbageURL)

        // 1. Sync load of truncated .avpp must fail transactionally with real Rust diagnostics.
        switch bridge.loadAvppWithResult(path: truncatedURL.path) {
        case .success:
            Issue.record("Expected truncated .avpp load to fail")
        case .failure(let error):
            #expect(error.status == .corruptDocument || error.status == .ioError)
            #expect(!error.diagnosticMessage.isEmpty)
            #expect(!error.isPoisoned)
            #expect(!error.isDeviceLost)
            #expect(!error.requiresEngineRecreation)
            #expect(bridge.lastError == error)
        }

        // Verify live engine is completely unpoisoned and still holds its 2 painted layers.
        #expect(!bridge.isPoisoned)
        #expect(!bridge.isDeviceLost)
        #expect(bridge.lastGPUErrorMessage() == nil)
        #expect(bridge.layerCount() == 2)
        let intactAfterSync = try #require(bridge.layerInfo(at: 1))
        #expect(intactAfterSync.name == "Capa Protegida")
        #expect(intactAfterSync.hasPaint)
        #expect(bridge.tickAndRender(dtSec: 1.0 / 60.0))

        // 2. Async background I/O load of corrupt garbage .avpp must also fail cleanly without poisoning.
        switch await bridge.loadAvppAsync(path: garbageURL.path) {
        case .success:
            Issue.record("Expected corrupt garbage .avpp async load to fail")
        case .failure(let error):
            #expect(error.status == .corruptDocument || error.status == .ioError)
            #expect(!error.diagnosticMessage.isEmpty)
            #expect(!error.isPoisoned)
            #expect(!error.isDeviceLost)
            #expect(!error.requiresEngineRecreation)
        }
        #expect(!bridge.isPerformingBackgroundIO)
        #expect(!bridge.isPoisoned)
        #expect(!bridge.isDeviceLost)
        #expect(bridge.lastGPUErrorMessage() == nil)
        #expect(bridge.layerCount() == 2)

        let intactAfterAsync = try #require(bridge.layerInfo(at: 1))
        #expect(intactAfterAsync.name == "Capa Protegida")
        #expect(intactAfterAsync.hasPaint)
        let paintedAfter = sampleCanvasUnbiased(on: bridge, x: 1024, y: 1024)
        #expect(!paintedAfter.recipe.isCleanWater)
        #expect(paintedAfter.recipe.dominantSlot == alizarinSlot)

        // Confirm engine still ticks and can save a fresh valid document afterwards.
        #expect(bridge.tickAndRender(dtSec: 1.0 / 60.0))
        let postRecoveryURL = tempDir.appendingPathComponent("post_corrupt_save.avpp")
        switch await bridge.saveAvppAsync(path: postRecoveryURL.path) {
        case .success:
            break
        case .failure(let error):
            Issue.record("Expected engine to remain healthy and savable after corrupt load, got \(error)")
        }
        let postRecoveryData = try Data(contentsOf: postRecoveryURL)
        #expect(postRecoveryData.count > 1024)
    }

    // MARK: - 4. PNG (8-bit Display P3) & JPEG Export from Swift

    @Test("PNG 8-bit Display P3 and JPEG exports produce valid image headers, sizes, and decodable 2K frames")
    func pngAndJpegExportFromSwift() async throws {
        let tempDir = try makeTempDirectory(prefix: "export")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bridge = try await makeHeadlessBridge(preset: .preset2K)
        defer { bridge.shutdown() }

        bridge.setTool(.watercolorMop)
        bridge.setPigmentIndex(UInt32(AvppPigmentId_UltramarineBlue.rawValue))
        bridge.setBrushSize(96.0)
        bridge.setBrushWater(0.75)
        bridge.setBrushLoad(0.86)
        await paintWetWatercolorStroke(
            on: bridge,
            from: CGPoint(x: 680, y: 920),
            to: CGPoint(x: 1360, y: 920),
            steps: 14,
            pressure: 0.80,
            startTime: 4.0,
            simFramesAfter: 8
        )

        bridge.setPigmentIndex(UInt32(AvppPigmentId_PyrrolRed.rawValue))
        await paintWetWatercolorStroke(
            on: bridge,
            from: CGPoint(x: 920, y: 680),
            to: CGPoint(x: 920, y: 1360),
            steps: 14,
            pressure: 0.80,
            startTime: 5.0,
            simFramesAfter: 8
        )

        // Sync PNG 8-bit Display P3 export.
        await Task.yield()
        let pngURL = tempDir.appendingPathComponent("watercolor_p3.png")
        switch bridge.exportImageWithResult(path: pngURL.path, format: .png8DisplayP3) {
        case .success:
            break
        case .failure(let error):
            Issue.record("PNG 8-bit Display P3 export failed: \(error.userFacingDiagnosticDetail)")
        }
        await Task.yield()

        let pngData = try Data(contentsOf: pngURL)
        #expect(pngData.count > 10_000)
        #expect(Array(pngData.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(pngData.range(of: Data("iCCP".utf8)) != nil, "Expected embedded Display P3 ICC profile chunk")

        let pngSource = try #require(CGImageSourceCreateWithURL(pngURL as CFURL, nil))
        let pngImage = try #require(CGImageSourceCreateImageAtIndex(pngSource, 0, nil))
        #expect(pngImage.width == 2048)
        #expect(pngImage.height == 2048)

        // Async JPEG Display P3 export via EngineFileIOActor.
        let jpegURL = tempDir.appendingPathComponent("watercolor_p3.jpg")
        switch await bridge.exportImageAsync(path: jpegURL.path, format: .jpegDisplayP3) {
        case .success:
            break
        case .failure(let error):
            Issue.record("Async JPEG export failed: \(error.userFacingDiagnosticDetail)")
        }
        #expect(!bridge.isPerformingBackgroundIO)

        let jpegData = try Data(contentsOf: jpegURL)
        #expect(jpegData.count > 10_000)
        #expect(Array(jpegData.prefix(3)) == [0xFF, 0xD8, 0xFF])
        #expect(Array(jpegData.suffix(2)) == [0xFF, 0xD9])

        let jpegSource = try #require(CGImageSourceCreateWithURL(jpegURL as CFURL, nil))
        let jpegImage = try #require(CGImageSourceCreateImageAtIndex(jpegSource, 0, nil))
        #expect(jpegImage.width == 2048)
        #expect(jpegImage.height == 2048)
    }

    // MARK: - 5. FFI Safety from Swift (Out-of-Range UInt32 Enum Arguments)

    @Test("Out-of-range UInt32 enum arguments fail cleanly with AvppStatus_InvalidArgument without poisoning engine")
    func outOfRangeEnumFFISafetyFromSwift() async throws {
        let invalidDiscriminants: [UInt32] = [9999, UInt32.max]

        // 1. Direct engine_create_headless validation on out-of-range presets.
        for bad in invalidDiscriminants {
            let handle = engine_create_headless(bad)
            #expect(handle == nil)
            assertInvalidArgumentRecorded(context: "engine_create_headless(\(bad))")
        }

        // 2. Live headless engine handle: pin known baseline state, then fuzz all enum-taking FFI calls.
        let bridge = try await makeHeadlessBridge(preset: .preset2K)
        defer { bridge.shutdown() }

        bridge.setSupport(kind: .hotPress, warmth: 0.44)
        #expect(bridge.supportKind() == .hotPress)
        #expect(bridge.layerInfo(at: 0)?.blendMode == .normal)

        let ranOnHandle: Bool? = bridge.withActiveRawHandle { handle in
            let tempExportPath = FileManager.default.temporaryDirectory
                .appendingPathComponent("avpp-invalid-export-\(UUID().uuidString).png").path
            var previewBuf = [UInt8](repeating: 0, count: 64 * 24 * 4)

            for bad in invalidDiscriminants {
                engine_set_tool(handle, bad)
                assertInvalidArgumentRecorded(context: "engine_set_tool(\(bad))")

                engine_set_pigment(handle, bad)
                assertInvalidArgumentRecorded(context: "engine_set_pigment(\(bad))")

                engine_set_canvas_preset(handle, bad)
                assertInvalidArgumentRecorded(context: "engine_set_canvas_preset(\(bad))")

                engine_set_support(handle, bad, 0.9)
                assertInvalidArgumentRecorded(context: "engine_set_support(\(bad))")

                engine_set_stabilization(handle, bad)
                assertInvalidArgumentRecorded(context: "engine_set_stabilization(\(bad))")

                engine_set_pressure_preset(handle, bad)
                assertInvalidArgumentRecorded(context: "engine_set_pressure_preset(\(bad))")

                engine_set_studio_theme(handle, bad)
                assertInvalidArgumentRecorded(context: "engine_set_studio_theme(\(bad))")

                engine_set_render_mode(handle, bad)
                assertInvalidArgumentRecorded(context: "engine_set_render_mode(\(bad))")

                let customOk = "Invalido".withCString { cName in
                    engine_set_custom_pigment(handle, 14, 0.3, 0.5, 0.7, bad, cName)
                }
                #expect(!customOk)
                assertInvalidArgumentRecorded(context: "engine_set_custom_pigment(opacity: \(bad))")

                let blendOk = engine_set_layer_blend_mode(handle, 0, bad)
                #expect(!blendOk)
                assertInvalidArgumentRecorded(context: "engine_set_layer_blend_mode(\(bad))")

                engine_stroke_mixing_tray_mode(handle, 200.0, 200.0, 195.0, 195.0, 0.6, true, bad)
                assertInvalidArgumentRecorded(context: "engine_stroke_mixing_tray_mode(\(bad))")

                let badRadius = engine_mixing_tray_brush_radius_norm(0.7, bad)
                #expect(badRadius == 0.0)
                assertInvalidArgumentRecorded(context: "engine_mixing_tray_brush_radius_norm(\(bad))")

                engine_new_document(handle, bad, UInt32(AvppSupportKind_ColdPressCotton.rawValue), 0.35)
                assertInvalidArgumentRecorded(context: "engine_new_document(preset: \(bad))")

                engine_new_document(handle, UInt32(AvppCanvasPreset_Canvas2K.rawValue), bad, 0.35)
                assertInvalidArgumentRecorded(context: "engine_new_document(support: \(bad))")

                let exportOk = tempExportPath.withCString { cPath in
                    engine_export_image(handle, cPath, bad)
                }
                #expect(!exportOk)
                assertInvalidArgumentRecorded(context: "engine_export_image(\(bad))")

                let previewOk = previewBuf.withUnsafeMutableBufferPointer { buf in
                    engine_render_brush_preview_rgba8(handle, bad, 64, 24, buf.baseAddress, UInt(buf.count))
                }
                #expect(!previewOk)
                assertInvalidArgumentRecorded(context: "engine_render_brush_preview_rgba8(\(bad))")
            }
            return true
        }
        #expect(ranOnHandle == true)

        // Engine must remain unpoisoned, healthy, and completely unmutated by invalid enum calls.
        #expect(!bridge.isPoisoned)
        #expect(!bridge.isDeviceLost)
        #expect(bridge.lastGPUErrorMessage() == nil)
        #expect(bridge.supportKind() == .hotPress)
        #expect(abs(bridge.supportWarmth() - 0.44) < 0.01)
        #expect(bridge.layerInfo(at: 0)?.blendMode == .normal)
        let telemetry = bridge.pollTelemetry()
        #expect(telemetry.canvasWidth == 2048)
        #expect(telemetry.canvasHeight == 2048)
        #expect(bridge.tickAndRender(dtSec: 1.0 / 60.0))
    }

    // MARK: - 6. Custom Pigment & Ceramic Mixing Tray Roundtrip from Swift

    @Test("Custom pigment slots and ceramic mixing tray mix, render, sample, and persist across .avpp")
    func customPigmentAndMixingTrayRoundtripFromSwift() async throws {
        let tempDir = try makeTempDirectory(prefix: "custom-tray")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bridge = try await makeHeadlessBridge(preset: .preset2K)
        defer { bridge.shutdown() }

        // Invalid custom slots must be rejected cleanly with InvalidArgument.
        #expect(!bridge.setCustomPigment(slot: 3, r: 0.8, g: 0.2, b: 0.4, opacity: .transparent, name: "Inválido"))
        #expect(bridge.lastError?.status == .invalidArgument)
        #expect(!bridge.setCustomPigment(slot: 16, r: 0.8, g: 0.2, b: 0.4, opacity: .opaque, name: "Fuera"))
        #expect(bridge.lastError?.status == .invalidArgument)

        // Define valid custom pigments in slots 14 & 15.
        #expect(
            bridge.setCustomPigment(
                slot: 14,
                r: 0.86,
                g: 0.16,
                b: 0.44,
                opacity: .transparent,
                name: "Rosa Quinacridona"
            )
        )
        #expect(
            bridge.setCustomPigment(
                slot: 15,
                r: 0.12,
                g: 0.68,
                b: 0.64,
                opacity: .semiOpaque,
                name: "Turquesa Cobalto"
            )
        )

        // Verify tray geometry queries and point snapping.
        let wells = EngineBridge.mixingTrayWellCenters()
        #expect(wells.count == 5)
        let firstWell = try #require(wells.first)
        let snapped = EngineBridge.snapMixingTrayPoint(x: firstWell.0, y: firstWell.1)
        #expect(snapped.wellID < 5)
        #expect((0.0...512.0).contains(snapped.x))
        #expect((0.0...512.0).contains(snapped.y))

        // Deposit custom slot 14 + Ultramarine slot 0 into well 0 and mix with MixBrush.
        bridge.depositPigmentOnTray(slot: 14, x: snapped.x, y: snapped.y, water: 0.72, load: 0.90)
        bridge.depositPigmentOnTray(slot: 0, x: snapped.x + 12.0, y: snapped.y + 8.0, water: 0.70, load: 0.75)

        bridge.strokeMixingTray(
            x: snapped.x + 10.0,
            y: snapped.y + 6.0,
            prevX: snapped.x,
            prevY: snapped.y,
            pressure: 0.75,
            isStart: true,
            mode: .mixBrush
        )
        bridge.strokeMixingTray(
            x: snapped.x + 2.0,
            y: snapped.y + 2.0,
            prevX: snapped.x + 10.0,
            prevY: snapped.y + 6.0,
            pressure: 0.72,
            isStart: false,
            mode: .mixBrush
        )
        bridge.commitMixingTrayStroke()

        // Rinse brush first so sampling proves the mixture truly came from the porcelain well.
        bridge.rinseBrush()
        let sampled = bridge.sampleMixingTray(x: snapped.x, y: snapped.y)
        #expect(!sampled.isCleanWater)
        #expect(sampled.totalWeight > 0.05)
        #expect(sampled.load > 0.05)
        #expect(
            sampled.slots[14] > 0.05,
            "Expected custom pigment slot 14 in sampled mixing tray recipe, got \(sampled.slots)"
        )

        // Apply the sampled recipe to the active brush and verify roundtrip getter.
        bridge.setPigmentRecipe(sampled)
        let activeRecipe = bridge.activePigmentRecipe()
        #expect(abs(activeRecipe.slots[14] - sampled.slots[14]) < 1e-4)
        #expect(abs(activeRecipe.water - sampled.water) < 1e-4)
        #expect(abs(activeRecipe.load - sampled.load) < 1e-4)

        await Task.yield()

        // Render Retina mixing tray image & brush preview strip on the headless GPU.
        let trayImage = try #require(bridge.renderMixingTrayImage())
        #expect(trayImage.width == EngineBridge.mixingTrayDimension)
        #expect(trayImage.height == EngineBridge.mixingTrayDimension)
        #expect(trayImage.width == 672)

        let previewImage = try #require(bridge.renderBrushPreview(tool: .watercolorRound, width: 256, height: 64))
        #expect(previewImage.width == 256)
        #expect(previewImage.height == 64)

        // Paint with the custom-pigment mixture, persist to .avpp, and verify tray mixture reloads cleanly.
        bridge.setTool(.watercolorRound)
        bridge.setBrushSize(68.0)
        await paintWetWatercolorStroke(
            on: bridge,
            from: CGPoint(x: 900, y: 1024),
            to: CGPoint(x: 1140, y: 1024),
            steps: 12,
            pressure: 0.80,
            startTime: 6.0,
            simFramesAfter: 8
        )

        let archiveURL = tempDir.appendingPathComponent("custom_pigment_tray.avpp")
        switch await bridge.saveAvppAsync(path: archiveURL.path) {
        case .success:
            break
        case .failure(let error):
            Issue.record("Failed saving custom pigment tray .avpp: \(error.userFacingDiagnosticDetail)")
        }

        let reloaded = try await makeHeadlessBridge(preset: .preset2K)
        defer { reloaded.shutdown() }
        switch await reloaded.loadAvppAsync(path: archiveURL.path) {
        case .success:
            break
        case .failure(let error):
            Issue.record("Failed loading custom pigment tray .avpp: \(error.userFacingDiagnosticDetail)")
        }

        // Rinse brush before sampling so we verify the loaded porcelain tray holds slot 14 pigment.
        reloaded.rinseBrush()
        let reloadedTraySample = reloaded.sampleMixingTray(x: snapped.x, y: snapped.y)
        #expect(!reloadedTraySample.isCleanWater)
        #expect(
            reloadedTraySample.slots[14] > 0.05,
            "Expected custom slot 14 tray mixture to survive .avpp roundtrip"
        )

        // Clear mixing tray + rinse brush (fallback is clean water) -> sampling empty porcelain returns clean water.
        reloaded.clearMixingTray()
        reloaded.rinseBrush()
        let clearedSample = reloaded.sampleMixingTray(x: snapped.x, y: snapped.y)
        #expect(clearedSample.isCleanWater)
        #expect(!reloaded.isPoisoned)
        #expect(!reloaded.isDeviceLost)
    }

    // MARK: - 7. Headless Lifecycle, ABI Enforcement & Recreation

    @Test("Instant drying and merge-down of a fully wet sheet run off the main actor and release the handle")
    func dryAndMergeDownRunInBackgroundLease() async throws {
        let bridge = try await makeHeadlessBridge(preset: .preset2K)
        defer { bridge.shutdown() }

        // Fully wet sheet: far above the synchronous-drying threshold.
        bridge.wetEntireSupport(amount: 1.0)
        _ = bridge.tickAndRender(dtSec: 1.0 / 60.0)
        let wet = bridge.pollTelemetry().activeTiles
        #expect(wet > StudioModel.synchronousDryWetTileLimit)

        let dryResult = await bridge.dryInstantlyAsync()
        if case .failure(let error) = dryResult {
            Issue.record("dryInstantlyAsync failed: \(error.userFacingDiagnosticDetail)")
        }
        #expect(!bridge.isPerformingBackgroundIO)
        #expect(bridge.isAttached)
        _ = bridge.tickAndRender(dtSec: 1.0 / 60.0)
        #expect(bridge.pollTelemetry().activeTiles == 0)

        // Merge a wet upper layer down in the background lease.
        let upper = bridge.addLayer(name: "Lavado húmedo")
        #expect(upper == 1)
        #expect(bridge.selectLayer(at: 1))
        bridge.wetEntireSupport(amount: 1.0)
        let mergeResult = await bridge.mergeLayerDownAsync(at: 1)
        if case .failure(let error) = mergeResult {
            Issue.record("mergeLayerDownAsync failed: \(error.userFacingDiagnosticDetail)")
        }
        #expect(bridge.layerCount() == 1)
        #expect(!bridge.isPerformingBackgroundIO)
        #expect(!bridge.isPoisoned)

        // Merging the bottom layer is rejected cleanly without poisoning the engine.
        let invalid = await bridge.mergeLayerDownAsync(at: 0)
        if case .success = invalid {
            Issue.record("mergeLayerDownAsync(at: 0) unexpectedly succeeded")
        }
        #expect(!bridge.isPoisoned)
        #expect(bridge.isAttached)
    }

    @Test("Stroke samples arriving during a background lease are kept beyond the ring capacity and flushed after")
    func leasedStrokeSamplesAreKeptLosslessly() async throws {
        let bridge = try await makeHeadlessBridge(preset: .preset2K)
        defer { bridge.shutdown() }

        bridge.wetEntireSupport(amount: 1.0)
        let lease = Task { @MainActor in await bridge.dryInstantlyAsync() }
        var spins = 0
        while !bridge.isPerformingBackgroundIO && spins < 1000 {
            await Task.yield()
            spins += 1
        }
        #expect(bridge.isPerformingBackgroundIO)

        // Synchronous main-actor enqueues cannot race the lease return, so this is deterministic.
        let total = StrokeSampleRingBuffer.capacity + 500
        for i in 0..<total {
            let phase: StrokePhaseChoice = i == 0 ? .down : (i == total - 1 ? .up : .move)
            bridge.enqueueStrokeSample(
                makeStrokeSample(
                    x: 400 + Float(i % 800),
                    y: 1024,
                    pressure: 0.6,
                    timeSec: 10.0 + Double(i) / 240.0,
                    phase: phase
                )
            )
        }
        #expect(bridge.bufferedStrokeSampleCount == total)

        _ = await lease.value
        #expect(!bridge.isPerformingBackgroundIO)
        #expect(bridge.bufferedStrokeSampleCount == 0)
        #expect(!bridge.isPoisoned)
    }

    @Test("Headless initialization creates GPU engine without CAMetalLayer, enforces ABI, and recreates cleanly")
    func headlessInitABIAndRecreation() async throws {
        // Verify ABI mismatch is rejected before calling into Rust engine creation (sync + async).
        let badVersion = EngineBridge.expectedABIVersion &+ 42
        let mismatched = EngineBridge(abiVersionProvider: { badVersion })
        #expect(mismatched.abiCompatibilityError?.isABIMismatch == true)
        switch mismatched.attachHeadlessWithResult(canvasPreset: .preset2K) {
        case .success:
            Issue.record("Expected attachHeadlessWithResult to fail on ABI mismatch")
        case .failure(let error):
            #expect(error.isABIMismatch)
            #expect(error.actualABIVersion == badVersion)
        }
        switch await mismatched.attachHeadlessAsync(canvasPreset: .preset2K) {
        case .success:
            Issue.record("Expected attachHeadlessAsync to fail on ABI mismatch")
        case .failure(let error):
            #expect(error.isABIMismatch)
            #expect(error.actualABIVersion == badVersion)
        }
        #expect(!mismatched.isAttached)

        // Attach real headless A4 Portrait engine via async off-main-thread path.
        let bridge = try await makeHeadlessBridge(preset: .a4Portrait)
        defer { bridge.shutdown() }

        let a4Telemetry = bridge.pollTelemetry()
        #expect(a4Telemetry.canvasWidth == 2048)
        #expect(a4Telemetry.canvasHeight == 2880)
        #expect(a4Telemetry.layerCount == 1)
        #expect(bridge.layerCount() == 1)
        #expect(bridge.tickAndRender(dtSec: 1.0 / 60.0))

        await Task.yield()

        // Verify synchronous attachHeadless Bool convenience wrapper also succeeds.
        let syncBridge = EngineBridge()
        defer { syncBridge.shutdown() }
        #expect(syncBridge.attachHeadless(canvasPreset: .preset2K))
        #expect(syncBridge.isAttached)
        #expect(syncBridge.pollTelemetry().canvasWidth == 2048)
        #expect(syncBridge.pollTelemetry().canvasHeight == 2048)
        syncBridge.shutdown()
        #expect(!syncBridge.isAttached)

        await Task.yield()

        // Recreate headless engine on a different preset without any CAMetalLayer.
        switch bridge.recreateAttachedEngine(canvasPreset: .preset2K) {
        case .success:
            break
        case .failure(let error):
            Issue.record("Expected headless recreateAttachedEngine to succeed, got \(error)")
        }
        let recreatedTelemetry = bridge.pollTelemetry()
        #expect(recreatedTelemetry.canvasWidth == 2048)
        #expect(recreatedTelemetry.canvasHeight == 2048)
        #expect(bridge.tickAndRender(dtSec: 1.0 / 60.0))
        #expect(!bridge.isPoisoned)
        #expect(!bridge.isDeviceLost)
    }

    // MARK: - Layered OpenRaster & Time-lapse Movie Export

    @Test("Layered OpenRaster and time-lapse movie export run in the background and leave the open document untouched")
    func openRasterAndTimelapseExportFromSwift() async throws {
        let tempDir = try makeTempDirectory(prefix: "layers-timelapse")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let bridge = try await makeHeadlessBridge(preset: .preset2K)
        defer { bridge.shutdown() }

        bridge.setTool(.watercolorRound)
        bridge.setBrushSize(96.0)
        bridge.setBrushWater(0.72)
        bridge.setBrushLoad(0.9)
        bridge.setPigmentIndex(UInt32(AvppPigmentId_UltramarineBlue.rawValue))
        await paintWetWatercolorStroke(
            on: bridge,
            from: CGPoint(x: 500, y: 900),
            to: CGPoint(x: 1500, y: 900),
            startTime: 1.0
        )
        _ = await waitForUndoReady(on: bridge)
        _ = bridge.addLayer(name: "Veladura")
        bridge.setPigmentIndex(UInt32(AvppPigmentId_IndianYellow.rawValue))
        await paintWetWatercolorStroke(
            on: bridge,
            from: CGPoint(x: 500, y: 1050),
            to: CGPoint(x: 1500, y: 1050),
            startTime: 3.0
        )
        _ = await waitForUndoReady(on: bridge)

        // OpenRaster: a ZIP whose first, stored entry is `mimetype` = `image/openraster`.
        let oraURL = tempDir.appendingPathComponent("obra.ora")
        switch await bridge.exportImageAsync(path: oraURL.path, format: .openRasterLayers) {
        case .success:
            break
        case .failure(let error):
            Issue.record("OpenRaster export failed: \(error.userFacingDiagnosticDetail)")
            return
        }
        let ora = try Data(contentsOf: oraURL)
        #expect(ora.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
        #expect(String(decoding: ora[30..<38], as: UTF8.self) == "mimetype")
        #expect(String(decoding: ora[38..<54], as: UTF8.self) == "image/openraster")
        #expect(ExportFormatChoice.openRasterLayers.fileExtension == "ora")

        // Quick Look: the thumbnail extension's reader finds `preview.png` in a saved document.
        let avppURL = tempDir.appendingPathComponent("obra.avpp")
        switch await bridge.saveAvppAsync(path: avppURL.path) {
        case .success:
            break
        case .failure(let error):
            Issue.record("Save failed: \(error.userFacingDiagnosticDetail)")
            return
        }
        let preview = try AvppPreviewReader.previewImage(at: avppURL)
        #expect(preview.width == 512 && preview.height == 512)

        let before = bridge.pollTelemetry()

        // Time-lapse: H.264 movie, one frame per history step plus a 2 s hold of the final state.
        let movieURL = tempDir.appendingPathComponent("proceso.mov")
        switch await bridge.exportImageAsync(path: movieURL.path, format: .timelapseMovie) {
        case .success:
            break
        case .failure(let error):
            Issue.record("Time-lapse export failed: \(error.userFacingDiagnosticDetail)")
            return
        }
        #expect(bridge.tickAndRender(dtSec: 1.0 / 60.0))
        let after = bridge.pollTelemetry()
        #expect(after.undoSteps == before.undoSteps, "time-lapse must not consume the live history")
        #expect(after.redoSteps == 0)
        #expect(after.undoSteps >= 2)
        #expect(!bridge.isPoisoned)

        let movieInfo = try await Self.inspectMovie(at: movieURL)
        #expect(movieInfo.trackCount == 1)
        let size = try #require(movieInfo.naturalSize)
        #expect(max(size.width, size.height) == CGFloat(TimelapseExportRunner.maxSide))
        let options = TimelapseMovieWriter.Options()
        let expectedFrames = Double(after.undoSteps + 1)
            + options.holdFinalFrameSeconds * Double(options.framesPerSecond)
        #expect(abs(movieInfo.durationSeconds - expectedFrames / Double(options.framesPerSecond)) < 0.2)
        #expect(movieInfo.readStarted)
        #expect(
            movieInfo.sampleCount >= Int(after.undoSteps) + 1,
            "samples=\(movieInfo.sampleCount) undoSteps=\(after.undoSteps)"
        )
    }

    private nonisolated static func inspectMovie(at movieURL: URL) async throws -> (
        trackCount: Int,
        naturalSize: CGSize?,
        durationSeconds: Double,
        readStarted: Bool,
        sampleCount: Int
    ) {
        let asset = AVURLAsset(url: movieURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let duration = try await asset.load(.duration).seconds
        guard let track = tracks.first else {
            return (tracks.count, nil, duration, false, 0)
        }
        let size = try await track.load(.naturalSize)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        let readStarted = reader.startReading()
        var samples = 0
        while output.copyNextSampleBuffer() != nil {
            samples += 1
        }
        return (tracks.count, size, duration, readStarted, samples)
    }

    // MARK: - 9. Masking Fluid, .avpp v2 hasMask & Undo/Redo (BL-023 / BL-024)

    @Test("Masking fluid reserve protects paper, persists hasMask across .avpp v2, and supports undo/redo with maskRemover")
    func maskingFluidAvppV2HasMaskAndUndoRedoRoundtrip() async throws {
        let tempDir = try makeTempDirectory(prefix: "masking-v2")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bridge = try await makeHeadlessBridge(preset: .preset2K)
        defer { bridge.shutdown() }

        let initialLayer0 = try #require(bridge.layerInfo(at: 0))
        #expect(!initialLayer0.hasMask)
        #expect(!initialLayer0.hasPaint)

        // 1. Paint masking fluid horizontally across y = 1024 and verify undo/redo toggles hasMask cleanly.
        bridge.setTool(.maskingFluid)
        bridge.setBrushSize(150.0)
        await paintWetWatercolorStroke(
            on: bridge,
            from: CGPoint(x: 820, y: 1024),
            to: CGPoint(x: 1228, y: 1024),
            steps: 20,
            pressure: 0.92,
            startTime: 1.0,
            simFramesAfter: 4
        )
        _ = await waitForUndoReady(on: bridge)

        let maskedLayer0 = try #require(bridge.layerInfo(at: 0))
        #expect(maskedLayer0.hasMask)
        #expect(!maskedLayer0.hasPaint)

        #expect(bridge.undo())
        #expect(bridge.tickAndRender(dtSec: 1.0 / 60.0))
        let unmaskedLayer0 = try #require(bridge.layerInfo(at: 0))
        #expect(!unmaskedLayer0.hasMask)

        #expect(bridge.redo())
        #expect(bridge.tickAndRender(dtSec: 1.0 / 60.0))
        let redoneMaskedLayer0 = try #require(bridge.layerInfo(at: 0))
        #expect(redoneMaskedLayer0.hasMask)

        // 2. Paint watercolor across the masked band; outside gets pigment, masked center remains clean paper.
        let ultramarineSlot = Int(AvppPigmentId_UltramarineBlue.rawValue)
        bridge.setTool(.watercolorRound)
        bridge.setPigmentIndex(UInt32(ultramarineSlot))
        bridge.setBrushSize(88.0)
        bridge.setBrushWater(0.80)
        bridge.setBrushLoad(0.90)
        await paintWetWatercolorStroke(
            on: bridge,
            from: CGPoint(x: 1024, y: 720),
            to: CGPoint(x: 1024, y: 1328),
            steps: 24,
            pressure: 0.88,
            startTime: 2.0,
            simFramesAfter: 12
        )

        let outsideBefore = sampleCanvasUnbiased(on: bridge, x: 1024, y: 760)
        #expect(!outsideBefore.recipe.isCleanWater)
        #expect(outsideBefore.recipe.dominantSlot == ultramarineSlot)

        let insideBefore = sampleCanvasUnbiased(on: bridge, x: 1024, y: 1024)
        #expect(!insideBefore.exactWetSample)
        #expect(insideBefore.recipe.isCleanWater)

        // 3. Save .avpp v2 and reload into a fresh engine -> verify hasMask == true and mask barrier survive.
        let avppURL = tempDir.appendingPathComponent("masked_v2.avpp")
        switch await bridge.saveAvppAsync(path: avppURL.path) {
        case .success:
            break
        case .failure(let error):
            Issue.record("saveAvppAsync failed for masked doc: \(error.userFacingDiagnosticDetail)")
            return
        }

        let reloaded = try await makeHeadlessBridge(preset: .preset2K)
        defer { reloaded.shutdown() }
        switch await reloaded.loadAvppAsync(path: avppURL.path) {
        case .success:
            break
        case .failure(let error):
            Issue.record("loadAvppAsync failed for masked doc: \(error.userFacingDiagnosticDetail)")
            return
        }
        #expect(reloaded.tickAndRender(dtSec: 1.0 / 60.0))

        let reloadedLayer0 = try #require(reloaded.layerInfo(at: 0))
        #expect(reloadedLayer0.hasMask)
        #expect(reloadedLayer0.hasPaint)

        let outsideReloaded = sampleCanvasUnbiased(on: reloaded, x: 1024, y: 760)
        #expect(!outsideReloaded.recipe.isCleanWater)
        #expect(outsideReloaded.recipe.dominantSlot == ultramarineSlot)

        let insideReloaded = sampleCanvasUnbiased(on: reloaded, x: 1024, y: 1024)
        #expect(insideReloaded.recipe.isCleanWater)

        // 4. Erase the mask with maskRemover, verify undo/redo of maskRemover, then verify lifted mask allows watercolor
        //    and undoing maskRemover restores the blocking mask barrier.
        reloaded.setTool(.maskRemover)
        reloaded.setBrushSize(220.0)
        for pass in 0..<2 {
            await paintWetWatercolorStroke(
                on: reloaded,
                from: CGPoint(x: 780, y: 1024),
                to: CGPoint(x: 1268, y: 1024),
                steps: 24,
                pressure: 1.0,
                startTime: 4.0 + Double(pass) * 1.0,
                simFramesAfter: 4
            )
            _ = await waitForUndoReady(on: reloaded)
        }
        let removerSteps = Int(reloaded.pollTelemetry().undoSteps)
        #expect(removerSteps >= 2)

        // Undo maskRemover strokes, then redo them cleanly before any subsequent stroke truncates the redo stack.
        for _ in 0..<removerSteps {
            #expect(reloaded.undo())
        }
        #expect(reloaded.tickAndRender(dtSec: 1.0 / 60.0))
        for _ in 0..<removerSteps {
            #expect(reloaded.redo())
        }
        #expect(reloaded.tickAndRender(dtSec: 1.0 / 60.0))

        // With redone maskRemover active, watercolor now deposits at (1024, 1024).
        reloaded.setTool(.watercolorRound)
        reloaded.setPigmentIndex(UInt32(ultramarineSlot))
        reloaded.setBrushSize(88.0)
        reloaded.setBrushWater(0.80)
        reloaded.setBrushLoad(0.90)
        await paintWetWatercolorStroke(
            on: reloaded,
            from: CGPoint(x: 940, y: 1024),
            to: CGPoint(x: 1108, y: 1024),
            steps: 12,
            pressure: 0.90,
            startTime: 8.0,
            simFramesAfter: 8
        )
        _ = await waitForUndoReady(on: reloaded)
        let paintedAfterMaskRemoval = sampleCanvasUnbiased(on: reloaded, x: 1024, y: 1024)
        #expect(!paintedAfterMaskRemoval.recipe.isCleanWater)
        #expect(paintedAfterMaskRemoval.recipe.dominantSlot == ultramarineSlot)

        // Undo watercolor + maskRemover -> reserve wall is restored and blocks a fresh wash at (1024, 1024).
        let stepsAfterPaint = Int(reloaded.pollTelemetry().undoSteps)
        for _ in 0..<stepsAfterPaint {
            #expect(reloaded.undo())
        }
        #expect(reloaded.tickAndRender(dtSec: 1.0 / 60.0))
        reloaded.setTool(.watercolorRound)
        reloaded.setPigmentIndex(UInt32(ultramarineSlot))
        reloaded.setBrushSize(88.0)
        reloaded.setBrushWater(0.80)
        reloaded.setBrushLoad(0.90)
        await paintWetWatercolorStroke(
            on: reloaded,
            from: CGPoint(x: 940, y: 1024),
            to: CGPoint(x: 1108, y: 1024),
            steps: 12,
            pressure: 0.90,
            startTime: 10.0,
            simFramesAfter: 8
        )
        let blockedAfterUndo = sampleCanvasUnbiased(on: reloaded, x: 1024, y: 1024)
        #expect(blockedAfterUndo.recipe.isCleanWater)
        #expect(!reloaded.isPoisoned)
    }

    // MARK: - 10. Undo/Redo of All 5 Layer Properties

    @Test("Undo and redo restore all 5 layer properties (opacity, visible, locked, blendMode, name) via EngineBridge and StudioModel")
    func layerFivePropertiesUndoRedoRoundtrip() async throws {
        let suiteName = "org.averypersonalpainter.tests.layers-undo.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let tempDir = try makeTempDirectory(prefix: "layers-undo")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let bridge = try await makeHeadlessBridge(preset: .preset2K)
        defer { bridge.shutdown() }

        let model = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: RecentDocumentsStore(
                defaults: defaults,
                storageKey: "test.layers.recents",
                requireExistingFiles: false
            ),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir),
            systemRecentDocumentRecorder: { _ in },
            engineBridge: bridge
        )
        defer { model.prepareForCleanTermination() }

        model.refreshLayersFromEngine()
        let initial = try #require(bridge.layerInfo(at: 0))
        let initialName = initial.name
        #expect(initial.visible)
        #expect(abs(initial.opacity - 1.0) < 1e-4)
        #expect(!initial.locked)
        #expect(initial.blendMode == .normal)

        // Mutate all 5 layer properties sequentially (each produces a distinct undo step).
        model.setLayerOpacity(at: 0, opacity: 0.42)
        model.setLayerVisibility(at: 0, visible: false)
        model.setLayerLocked(at: 0, locked: true)
        model.setLayerBlendMode(at: 0, mode: .multiplyGlaze)
        model.renameLayer(at: 0, name: "Cielo Acuarela")

        let mutatedBridge = try #require(bridge.layerInfo(at: 0))
        let mutatedModel = try #require(model.layers.first)
        for snapshot in [mutatedBridge, mutatedModel] {
            #expect(abs(snapshot.opacity - 0.42) < 0.01)
            #expect(!snapshot.visible)
            #expect(snapshot.locked)
            #expect(snapshot.blendMode == .multiplyGlaze)
            #expect(snapshot.name == "Cielo Acuarela")
        }

        // Undo 1: name
        model.undo()
        #expect(bridge.layerInfo(at: 0)?.name == initialName)
        #expect(model.layers.first?.name == initialName)
        #expect(bridge.layerInfo(at: 0)?.blendMode == .multiplyGlaze)

        // Undo 2: blendMode
        model.undo()
        #expect(bridge.layerInfo(at: 0)?.blendMode == .normal)
        #expect(model.layers.first?.blendMode == .normal)
        #expect(bridge.layerInfo(at: 0)?.locked == true)

        // Undo 3: locked
        model.undo()
        #expect(bridge.layerInfo(at: 0)?.locked == false)
        #expect(model.layers.first?.locked == false)
        #expect(bridge.layerInfo(at: 0)?.visible == false)

        // Undo 4: visible
        model.undo()
        #expect(bridge.layerInfo(at: 0)?.visible == true)
        #expect(model.layers.first?.visible == true)
        #expect(abs((bridge.layerInfo(at: 0)?.opacity ?? 0.0) - 0.42) < 0.01)

        // Undo 5: opacity
        model.undo()
        #expect(abs((bridge.layerInfo(at: 0)?.opacity ?? 0.0) - 1.0) < 1e-3)
        #expect(abs((model.layers.first?.opacity ?? 0.0) - 1.0) < 1e-3)

        // Redo all 5 in order
        for _ in 0..<5 {
            model.redo()
        }
        let redoneBridge = try #require(bridge.layerInfo(at: 0))
        let redoneModel = try #require(model.layers.first)
        for snapshot in [redoneBridge, redoneModel] {
            #expect(abs(snapshot.opacity - 0.42) < 0.01)
            #expect(!snapshot.visible)
            #expect(snapshot.locked)
            #expect(snapshot.blendMode == .multiplyGlaze)
            #expect(snapshot.name == "Cielo Acuarela")
        }
        #expect(!bridge.isPoisoned)
    }

    // MARK: - 11. A4 300 ppi Portrait & Landscape Roundtrip

    @Test("a4Portrait300 (2496x3520) and a4Landscape300 (3520x2496) paint, save/load .avpp, and export exact pixel dimensions")
    func a4300DpiRoundtripAndExportDimensions() async throws {
        let tempDir = try makeTempDirectory(prefix: "a4-300")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cases: [(preset: CanvasPresetChoice, width: UInt32, height: UInt32, tag: String)] = [
            (.a4Portrait300, 2496, 3520, "a4_portrait_300"),
            (.a4Landscape300, 3520, 2496, "a4_landscape_300"),
        ]

        for entry in cases {
            let bridge = try await makeHeadlessBridge(preset: entry.preset)
            defer { bridge.shutdown() }

            let initialTelemetry = bridge.pollTelemetry()
            #expect(initialTelemetry.canvasWidth == entry.width)
            #expect(initialTelemetry.canvasHeight == entry.height)
            #expect(
                CanvasPresetChoice.matchingDimensions(
                    width: initialTelemetry.canvasWidth,
                    height: initialTelemetry.canvasHeight
                ) == entry.preset
            )

            let cx = Float(entry.width) * 0.5
            let cy = Float(entry.height) * 0.5
            let alizarinSlot = Int(AvppPigmentId_AlizarinCrimson.rawValue)
            bridge.setTool(.watercolorRound)
            bridge.setPigmentIndex(UInt32(alizarinSlot))
            bridge.setBrushSize(96.0)
            bridge.setBrushWater(0.75)
            bridge.setBrushLoad(0.88)
            await paintWetWatercolorStroke(
                on: bridge,
                from: CGPoint(x: Double(cx - 200), y: Double(cy)),
                to: CGPoint(x: Double(cx + 200), y: Double(cy)),
                steps: 14,
                pressure: 0.85,
                startTime: 1.0,
                simFramesAfter: 8
            )

            let paintedSample = sampleCanvasUnbiased(on: bridge, x: cx, y: cy)
            #expect(!paintedSample.recipe.isCleanWater)
            #expect(paintedSample.recipe.dominantSlot == alizarinSlot)

            let avppURL = tempDir.appendingPathComponent("\(entry.tag).avpp")
            switch await bridge.saveAvppAsync(path: avppURL.path) {
            case .success:
                break
            case .failure(let error):
                Issue.record("saveAvppAsync(\(entry.tag)) failed: \(error.userFacingDiagnosticDetail)")
                return
            }

            let reloaded = try await makeHeadlessBridge(preset: .preset2K)
            defer { reloaded.shutdown() }
            switch await reloaded.loadAvppAsync(path: avppURL.path) {
            case .success:
                break
            case .failure(let error):
                Issue.record("loadAvppAsync(\(entry.tag)) failed: \(error.userFacingDiagnosticDetail)")
                return
            }
            #expect(reloaded.tickAndRender(dtSec: 1.0 / 60.0))

            let reloadedTelemetry = reloaded.pollTelemetry()
            #expect(reloadedTelemetry.canvasWidth == entry.width)
            #expect(reloadedTelemetry.canvasHeight == entry.height)
            #expect(
                CanvasPresetChoice.matchingDimensions(
                    width: reloadedTelemetry.canvasWidth,
                    height: reloadedTelemetry.canvasHeight
                ) == entry.preset
            )
            let reloadedSample = sampleCanvasUnbiased(on: reloaded, x: cx, y: cy)
            #expect(!reloadedSample.recipe.isCleanWater)
            #expect(reloadedSample.recipe.dominantSlot == alizarinSlot)

            let pngURL = tempDir.appendingPathComponent("\(entry.tag).png")
            switch await reloaded.exportImageAsync(path: pngURL.path, format: .png8DisplayP3) {
            case .success:
                break
            case .failure(let error):
                Issue.record("exportImageAsync(\(entry.tag)) failed: \(error.userFacingDiagnosticDetail)")
                return
            }
            let pngSource = try #require(CGImageSourceCreateWithURL(pngURL as CFURL, nil))
            let pngImage = try #require(CGImageSourceCreateImageAtIndex(pngSource, 0, nil))
            #expect(pngImage.width == Int(entry.width))
            #expect(pngImage.height == Int(entry.height))
        }
    }

    // MARK: - 12. Custom Canvas Dimensions End-to-End (BL-004)

    @Test("Custom(w, h) validates, snaps, rejects invalid bounds, roundtrips .avpp v2, and handles setCanvasPreset/newDocument")
    func customCanvasDimensionsEndToEnd() async throws {
        let tempDir = try makeTempDirectory(prefix: "custom-canvas")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Validation & snapping contract (64 px alignment, [512, 8192], <= 4096 tiles).
        let exactA = try #require(EngineBridge.validateCustomCanvasDimensions(width: 1280, height: 1920))
        #expect(exactA == (1280, 1920))
        let exactB = try #require(EngineBridge.validateCustomCanvasDimensions(width: 2560, height: 1600))
        #expect(exactB == (2560, 1600))
        let snapped1440 = try #require(EngineBridge.validateCustomCanvasDimensions(width: 2560, height: 1440))
        #expect(snapped1440 == (2560, 1472))
        let snapped = try #require(EngineBridge.validateCustomCanvasDimensions(width: 1000, height: 1000))
        #expect(snapped == (1024, 1024))
        let maxBudget = try #require(EngineBridge.validateCustomCanvasDimensions(width: 8192, height: 2048))
        #expect(maxBudget == (8192, 2048))

        #expect(EngineBridge.validateCustomCanvasDimensions(width: 8192, height: 8192) == nil)
        #expect(EngineBridge.validateCustomCanvasDimensions(width: 8192, height: 4096) == nil)
        #expect(EngineBridge.validateCustomCanvasDimensions(width: 0, height: 1024) == nil)
        #expect(EngineBridge.validateCustomCanvasDimensions(width: -64, height: 1024) == nil)

        // 2. Headless creation rejects out-of-bounds, < 512, and unaligned dimensions cleanly.
        for (badW, badH) in [(8192, 8192), (256, 512), (1000, 1000)] {
            let badBridge = EngineBridge()
            defer { badBridge.shutdown() }
            switch badBridge.attachHeadlessWithResult(canvasPreset: .custom(width: badW, height: badH)) {
            case .success:
                Issue.record("Expected attachHeadlessWithResult(\(badW)x\(badH)) to reject invalid custom dimensions")
            case .failure(let error):
                #expect(error.status == .invalidArgument)
                #expect(!error.isPoisoned)
            }
            #expect(!badBridge.isAttached)
        }

        // 3. Valid custom 1280x1920 headless engine -> paint -> .avpp v2 save/load -> PNG export.
        let custom1280x1920 = CanvasPresetChoice.custom(width: 1280, height: 1920)
        let bridge = try await makeHeadlessBridge(preset: custom1280x1920)
        defer { bridge.shutdown() }

        let t0 = bridge.pollTelemetry()
        #expect(t0.canvasWidth == 1280)
        #expect(t0.canvasHeight == 1920)
        #expect(
            CanvasPresetChoice.matchingDimensions(width: t0.canvasWidth, height: t0.canvasHeight)
                == custom1280x1920
        )

        let phthaloSlot = Int(AvppPigmentId_PhthaloBlue.rawValue)
        bridge.setTool(.watercolorRound)
        bridge.setPigmentIndex(UInt32(phthaloSlot))
        bridge.setBrushSize(72.0)
        bridge.setBrushWater(0.74)
        bridge.setBrushLoad(0.86)
        await paintWetWatercolorStroke(
            on: bridge,
            from: CGPoint(x: 480, y: 960),
            to: CGPoint(x: 800, y: 960),
            steps: 14,
            pressure: 0.85,
            startTime: 1.0,
            simFramesAfter: 8
        )

        let customAvppURL = tempDir.appendingPathComponent("custom_1280x1920.avpp")
        switch await bridge.saveAvppAsync(path: customAvppURL.path) {
        case .success:
            break
        case .failure(let error):
            Issue.record("saveAvppAsync custom failed: \(error.userFacingDiagnosticDetail)")
            return
        }

        let reloaded = try await makeHeadlessBridge(preset: .preset2K)
        defer { reloaded.shutdown() }
        switch await reloaded.loadAvppAsync(path: customAvppURL.path) {
        case .success:
            break
        case .failure(let error):
            Issue.record("loadAvppAsync custom failed: \(error.userFacingDiagnosticDetail)")
            return
        }
        #expect(reloaded.tickAndRender(dtSec: 1.0 / 60.0))

        let reloadedTelemetry = reloaded.pollTelemetry()
        #expect(reloadedTelemetry.canvasWidth == 1280)
        #expect(reloadedTelemetry.canvasHeight == 1920)
        #expect(
            CanvasPresetChoice.matchingDimensions(
                width: reloadedTelemetry.canvasWidth,
                height: reloadedTelemetry.canvasHeight
            ) == custom1280x1920
        )
        let customSample = sampleCanvasUnbiased(on: reloaded, x: 640, y: 960)
        #expect(!customSample.recipe.isCleanWater)
        #expect(customSample.recipe.dominantSlot == phthaloSlot)

        let pngURL = tempDir.appendingPathComponent("custom_1280x1920.png")
        switch await reloaded.exportImageAsync(path: pngURL.path, format: .png8DisplayP3) {
        case .success:
            break
        case .failure(let error):
            Issue.record("exportImageAsync custom failed: \(error.userFacingDiagnosticDetail)")
            return
        }
        let pngSource = try #require(CGImageSourceCreateWithURL(pngURL as CFURL, nil))
        let pngImage = try #require(CGImageSourceCreateImageAtIndex(pngSource, 0, nil))
        #expect(pngImage.width == 1280)
        #expect(pngImage.height == 1920)

        // 4. setCanvasPreset and newDocument with valid .custom(2560, 1600) and non-destructive rejection on invalid bounds.
        #expect(reloaded.setCanvasPreset(.custom(width: 2560, height: 1600)))
        let switchedTelemetry = reloaded.pollTelemetry()
        #expect(switchedTelemetry.canvasWidth == 2560)
        #expect(switchedTelemetry.canvasHeight == 1600)

        for invalid in [
            CanvasPresetChoice.custom(width: 8192, height: 8192),
            .custom(width: 256, height: 512),
            .custom(width: 1000, height: 1000),
            .custom(width: 2560, height: 1440), // non-multiple of 64
        ] {
            #expect(!reloaded.setCanvasPreset(invalid))
            #expect(reloaded.lastError?.status == .invalidArgument)
            #expect(!reloaded.isPoisoned)
            #expect(reloaded.pollTelemetry().canvasWidth == 2560)
            #expect(reloaded.pollTelemetry().canvasHeight == 1600)
        }

        #expect(reloaded.newDocument(preset: .custom(width: 1280, height: 1920), support: .hotPress, warmth: 0.40))
        #expect(reloaded.pollTelemetry().canvasWidth == 1280)
        #expect(reloaded.pollTelemetry().canvasHeight == 1920)
        #expect(reloaded.supportKind() == .hotPress)

        #expect(!reloaded.newDocument(preset: .custom(width: 8192, height: 8192), support: .rough, warmth: 0.60))
        #expect(reloaded.lastError?.status == .invalidArgument)
        #expect(!reloaded.isPoisoned)
        #expect(reloaded.pollTelemetry().canvasWidth == 1280)
        #expect(reloaded.pollTelemetry().canvasHeight == 1920)
        #expect(reloaded.supportKind() == .hotPress)
    }
}
