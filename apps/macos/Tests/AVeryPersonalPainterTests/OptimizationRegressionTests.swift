import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AVeryPersonalPainterCore

@Suite("macOS Energy, Scheduling, Autosave, Lazy Media & Memory Optimizations")
struct OptimizationRegressionTests {
    // MARK: - Helpers

    private func makeIsolatedDefaults(prefix: String) -> (UserDefaults, String) {
        let suiteName = "org.averypersonalpainter.tests.opt.\(prefix).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-opt-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writePNG(to url: URL, width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = r
            bytes[i + 1] = g
            bytes[i + 2] = b
            bytes[i + 3] = 255
        }
        let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
              let cg = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              ) else {
            Issue.record("Failed to create test PNG at \(url.path)")
            return
        }
        CGImageDestinationAddImage(dest, cg, nil)
        try #require(CGImageDestinationFinalize(dest))
    }

    private func storedZip(name: String, payload: [UInt8]) -> [UInt8] {
        func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
        func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) } }
        let nameBytes = Array(name.utf8)
        var local: [UInt8] = le32(0x0403_4B50) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0)
        local += le32(0) + le32(UInt32(payload.count)) + le32(UInt32(payload.count))
        local += le16(UInt16(nameBytes.count)) + le16(0) + nameBytes + payload
        var central: [UInt8] = le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(0)
        central += le16(0) + le16(0) + le32(0) + le32(UInt32(payload.count)) + le32(UInt32(payload.count))
        central += le16(UInt16(nameBytes.count)) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(0)
        central += nameBytes
        var eocd: [UInt8] = le32(0x0605_4B50) + le16(0) + le16(0) + le16(1) + le16(1)
        eocd += le32(UInt32(central.count)) + le32(UInt32(local.count)) + le16(0)
        return local + central + eocd
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        pollInterval: Duration = .milliseconds(15),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if await condition() {
                return true
            }
            try? await Task.sleep(for: pollInterval)
        }
        return await condition()
    }

    // MARK: - P0 #1, P0 #2, P2 #11: CanvasFrameSchedulingPolicy

    @Test("Dry idle canvas pauses in 3 frames even when Telemetry HUD is enabled")
    func dryIdleCanvasPausesWithTelemetryHUDEnabled() {
        var policy = CanvasFrameSchedulingPolicy()
        let input = CanvasFrameSchedulingInput(
            isWindowVisible: true,
            isActivelyPainting: false,
            wetStatus: .dry,
            activeTiles: 0,
            simHz: 60,
            showTelemetryHUD: true
        )

        let wake = policy.recordRedrawRequest(interactive: false, input: input)
        #expect(!wake.shouldPause)
        #expect(wake.frameRateTier == .passiveSimulation60Hz)
        #expect(policy.idleFramesRemaining == CanvasFrameSchedulingPolicy.discreteRedrawCoastFrames)

        // Coast down exactly `discreteRedrawCoastFrames` (3) frames and pause.
        var pausedAtFrame: Int?
        for frame in 1...6 {
            let decision = policy.evaluateAfterFrame(input: input)
            if decision.shouldPause {
                pausedAtFrame = frame
                break
            }
        }
        #expect(pausedAtFrame == CanvasFrameSchedulingPolicy.discreteRedrawCoastFrames)
    }

    @Test("Dynamic ProMotion frame-rate tiers: 120 Hz interactive, 60 Hz passive drying, 30 Hz degraded sim")
    func dynamicFrameRateTiersMatchWorkload() {
        var policy = CanvasFrameSchedulingPolicy()

        let painting = CanvasFrameSchedulingInput(
            isActivelyPainting: true,
            wetStatus: .wetActive,
            activeTiles: 64,
            simHz: 60
        )
        let dPaint = policy.evaluateAfterFrame(input: painting)
        #expect(!dPaint.shouldPause)
        #expect(dPaint.frameRateTier == .interactive120Hz)
        #expect(dPaint.frameRateTier.preferredHz == 120)

        let cameraGesture = CanvasFrameSchedulingInput(
            isCameraGestureActive: true,
            wetStatus: .dry,
            activeTiles: 0,
            simHz: 60
        )
        let dCam = policy.evaluateAfterFrame(input: cameraGesture)
        #expect(!dCam.shouldPause)
        #expect(dCam.frameRateTier == .interactive120Hz)

        let passiveDry60 = CanvasFrameSchedulingInput(
            wetStatus: .wetActive,
            activeTiles: 42,
            simHz: 60
        )
        let dDry60 = policy.evaluateAfterFrame(input: passiveDry60)
        #expect(!dDry60.shouldPause)
        #expect(dDry60.frameRateTier == .passiveSimulation60Hz)
        #expect(dDry60.frameRateTier.maximumHz == 60)

        let passiveDry30 = CanvasFrameSchedulingInput(
            wetStatus: .wetActive,
            activeTiles: 1024,
            simHz: 30
        )
        let dDry30 = policy.evaluateAfterFrame(input: passiveDry30)
        #expect(!dDry30.shouldPause)
        #expect(dDry30.frameRateTier == .passiveSimulation30Hz)
        #expect(dDry30.frameRateTier.maximumHz == 30)
    }

    @Test("wetPaused settles cleanly to 0 Hz when idle without gravity, but keeps flowing when tilted")
    func wetPausedSettlesAndPausesWithoutGravity() {
        var policy = CanvasFrameSchedulingPolicy()
        let pausedFlat = CanvasFrameSchedulingInput(
            hasGravityTilt: false,
            wetStatus: .wetPaused,
            activeTiles: 32,
            simHz: 60
        )

        let wake = policy.recordRedrawRequest(interactive: true, input: pausedFlat)
        #expect(!wake.shouldPause)

        var paused = false
        for _ in 0..<(CanvasFrameSchedulingPolicy.wetPausedSettleFrames + 10) {
            let decision = policy.evaluateAfterFrame(input: pausedFlat)
            if decision.shouldPause {
                paused = true
                break
            }
            #expect(decision.frameRateTier == .passiveSimulation60Hz)
        }
        #expect(paused, "Expected wetPaused flat sheet to settle and pause instead of spinning indefinitely")

        // Adding gravity tilt resumes passive flow cleanly.
        let pausedTilted = CanvasFrameSchedulingInput(
            hasGravityTilt: true,
            wetStatus: .wetPaused,
            activeTiles: 32,
            simHz: 60
        )
        let tiltedDecision = policy.evaluateAfterFrame(input: pausedTilted)
        #expect(!tiltedDecision.shouldPause)
        #expect(tiltedDecision.frameRateTier == .passiveSimulation60Hz)
    }

    @Test("Occluded, minimized, hidden, or background-IO states immediately pause display link")
    func invisibilityAndBackgroundIOForceImmediatePause() {
        let blockedStates: [CanvasFrameSchedulingInput] = [
            CanvasFrameSchedulingInput(isWindowVisible: false, isActivelyPainting: true, wetStatus: .wetActive, activeTiles: 10),
            CanvasFrameSchedulingInput(isWindowMiniaturized: true, wetStatus: .wetActive, activeTiles: 10),
            CanvasFrameSchedulingInput(isAppHidden: true, wetStatus: .wetActive, activeTiles: 10),
            CanvasFrameSchedulingInput(isPerformingBackgroundIO: true, wetStatus: .wetActive, activeTiles: 10),
        ]

        for input in blockedStates {
            var policy = CanvasFrameSchedulingPolicy()
            let onRedraw = policy.recordRedrawRequest(interactive: true, input: input)
            #expect(onRedraw.shouldPause)
            let afterFrame = policy.evaluateAfterFrame(input: input)
            #expect(afterFrame.shouldPause)
        }
    }

    // MARK: - P0 #3: Periodic Autosave Monotonic Revision Skip

    @Test("Periodic autosave skips redundant writes while idle with zero new edits and catches concurrent edits")
    @MainActor
    func periodicAutosaveSkipsRedundantIdleSnapshots() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults(prefix: "autosave-rev")
        let tempDir = try makeTempDir(prefix: "autosave-rev")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let bridge = EngineBridge()
        defer { bridge.shutdown() }
        let attachResult = await bridge.attachHeadlessAsync(canvasPreset: .preset2K)
        if case .failure(let error) = attachResult {
            Issue.record("Headless attach failed: \(error)")
            return
        }

        var asyncAutosaveCount = 0
        var syncAutosaveCount = 0
        var controllerBox: DocumentController?
        var injectEditDuringAutosave = false

        let handlers = DocumentFileIOHandlers(
            saveAsync: { _ in .success(()) },
            loadAsync: { _ in .success(()) },
            exportAsync: { _, _ in .success(()) },
            autosaveAsync: { _ in
                asyncAutosaveCount += 1
                if injectEditDuringAutosave {
                    injectEditDuringAutosave = false
                    controllerBox?.markDocumentDirty()
                }
                return .success(())
            },
            saveSync: { _ in .success(()) },
            loadSync: { _ in .success(()) },
            exportSync: { _, _ in .success(()) },
            autosaveSync: { _ in
                syncAutosaveCount += 1
                return true
            }
        )

        let controller = DocumentController(
            engineBridge: bridge,
            userDefaults: defaults,
            recentDocumentsStore: RecentDocumentsStore(
                defaults: defaults,
                storageKey: "test.autosave.recents",
                requireExistingFiles: false
            ),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir),
            ioHandlers: handlers,
            systemRecentDocumentRecorder: { _ in }
        )
        controllerBox = controller

        // Clean canvas: zero autosaves.
        #expect(!controller.hasUnautosavedChanges)
        #expect(await controller.performPeriodicAutosaveIfNeededAsync() == false)
        #expect(asyncAutosaveCount == 0)

        // Single edit -> first autosave writes once.
        controller.markDocumentDirty()
        #expect(controller.hasUnsavedChanges)
        #expect(controller.hasUnautosavedChanges)
        #expect(await controller.performPeriodicAutosaveIfNeededAsync() == true)
        #expect(asyncAutosaveCount == 1)
        #expect(controller.hasUnsavedChanges)
        #expect(!controller.hasUnautosavedChanges)

        // Repeated 60 s ticks while idle with no new edits MUST skip completely (both async & sync).
        #expect(await controller.performPeriodicAutosaveIfNeededAsync() == false)
        #expect(await controller.performPeriodicAutosaveIfNeededAsync() == false)
        #expect(controller.performPeriodicAutosaveIfNeeded() == false)
        #expect(asyncAutosaveCount == 1)
        #expect(syncAutosaveCount == 0)

        // A new edit bumps dirtyRevision -> next tick autosaves; if another edit arrives mid-autosave,
        // `hasUnautosavedChanges` remains true so the concurrent edit is never dropped!
        controller.markDocumentDirty()
        injectEditDuringAutosave = true
        #expect(await controller.performPeriodicAutosaveIfNeededAsync() == true)
        #expect(asyncAutosaveCount == 2)
        #expect(controller.hasUnautosavedChanges)

        // Following tick captures the mid-autosave edit, then goes quiet again.
        #expect(await controller.performPeriodicAutosaveIfNeededAsync() == true)
        #expect(asyncAutosaveCount == 3)
        #expect(!controller.hasUnautosavedChanges)

        // Explicit save clears unsaved & unautosaved state.
        controller.markDocumentDirty()
        let saveURL = tempDir.appendingPathComponent("obra.avpp")
        _ = await controller.saveDocumentAsync(to: saveURL)
        #expect(!controller.hasUnsavedChanges)
        #expect(!controller.hasUnautosavedChanges)
        #expect(await controller.performPeriodicAutosaveIfNeededAsync() == false)
        #expect(asyncAutosaveCount == 3)
    }

    // MARK: - P1 #9: ReferenceImageModel Lazy Load, Async Tone Render & Cache Eviction

    @Test("ReferenceImageModel evicts caches on panel close and reloads lazily off main actor")
    @MainActor
    func referenceImageEvictionAndLazyReload() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults(prefix: "ref-evict")
        let tempDir = try makeTempDir(prefix: "ref-evict")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let pngURL = tempDir.appendingPathComponent("estudio-ref.png")
        try writePNG(to: pngURL, width: 256, height: 192, r: 40, g: 130, b: 215)

        let refModel = ReferenceImageModel(userDefaults: defaults)
        refModel.loadReferenceImageAsync(from: pngURL, persistBookmark: true)

        let loaded = await waitUntil {
            refModel.referenceImage != nil && refModel.referenceSamplingBitmap != nil
        }
        #expect(loaded)
        #expect(refModel.cachedDisplayReferenceCGImage(for: .original) != nil)

        // Async off-main CoreImage tone render populates cache without blocking MainActor.
        let prevRev = refModel.toneCacheRevision
        refModel.prepareDisplayReferenceCGImageAsync(for: .posterize3)
        let toneReady = await waitUntil {
            refModel.toneCacheRevision > prevRev && refModel.cachedToneImageCount >= 2
        }
        #expect(toneReady)

        // Closing the Reference Panel evicts all rendered pixel buffers & tone caches while keeping URL/bookmark.
        refModel.evictDisplayCachesOnPanelClose()
        #expect(refModel.cachedToneImageCount == 0)
        #expect(refModel.referenceImage == nil)
        #expect(refModel.referenceSamplingBitmap == nil)
        #expect(refModel.cachedDisplayReferenceCGImage(for: .original) == nil)
        #expect(refModel.canReloadReferenceFromDisk)

        // Reopening lazily restores off main actor cleanly.
        refModel.restoreSavedReferenceImageAsync()
        let restored = await waitUntil {
            refModel.referenceImage != nil && refModel.referenceSamplingBitmap != nil
        }
        #expect(restored)

        // Starting a fresh StudioModel with closed Reference Panel must NOT eagerly decode at handleEngineAttached().
        let studio = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: RecentDocumentsStore(
                defaults: defaults,
                storageKey: "test.ref.recents",
                requireExistingFiles: false
            ),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir),
            systemRecentDocumentRecorder: { _ in }
        )
        defer { studio.prepareForCleanTermination() }
        studio.handleEngineAttached()
        #expect(!studio.isReferenceWindowOpen)
        #expect(studio.referenceImage == nil)
    }

    // MARK: - P1 #4 & P1 #7: Stroke-Dim Hold Debounce & Lazy Mixing Tray Gating

    @Test("ChromeState debounces stroke-dim restoration across rapid strokes")
    @MainActor
    func chromeStrokeDimHoldDebounce() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults(prefix: "chrome-dim")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let chrome = ChromeState(userDefaults: defaults)
        chrome.chromeDimRestoreDelay = .milliseconds(60)
        defer { chrome.cancelPendingTasks() }

        #expect(!chrome.isChromeDimmedForStroke)

        // Pen-down immediately dims chrome.
        chrome.isActivelyPainting = true
        #expect(chrome.isChromeDimmedForStroke)

        // Pen-up holds dim across rapid sketching gap (< 60 ms).
        chrome.isActivelyPainting = false
        try await Task.sleep(for: .milliseconds(20))
        #expect(chrome.isChromeDimmedForStroke)

        // Next rapid stroke cancels pending restore cleanly.
        chrome.isActivelyPainting = true
        try await Task.sleep(for: .milliseconds(70))
        #expect(chrome.isChromeDimmedForStroke)

        // Final pen-up restores chrome cleanly once hold window elapses.
        chrome.isActivelyPainting = false
        let restored = await waitUntil { !chrome.isChromeDimmedForStroke }
        #expect(restored)
    }

    @Test("Mixing tray defers GPU readbacks when folded and skips unchanged re-renders when unfolded")
    @MainActor
    func mixingTrayLazyGatingAndDirtyGenerationSkip() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults(prefix: "tray-lazy")
        let tempDir = try makeTempDir(prefix: "tray-lazy")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let bridge = EngineBridge()
        defer { bridge.shutdown() }
        let attached = await bridge.attachHeadlessAsync(canvasPreset: .preset2K)
        if case .failure(let error) = attached {
            Issue.record("Headless attach failed: \(error)")
            return
        }

        let model = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: RecentDocumentsStore(
                defaults: defaults,
                storageKey: "test.tray.recents",
                requireExistingFiles: false
            ),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir),
            systemRecentDocumentRecorder: { _ in },
            engineBridge: bridge
        )
        defer { model.prepareForCleanTermination() }

        // Palette is folded -> refreshMixingTrayImage() must skip the 1.8 MB GPU readback.
        #expect(!model.isPaletteUnfolded)
        model.refreshMixingTrayImage()
        #expect(model.mixingTrayImage == nil)
        #expect(model.mixingTrayRevision == 0)

        // Unfolding the palette renders once.
        model.togglePalette()
        #expect(model.isPaletteUnfolded)
        #expect(model.mixingTrayImage != nil)
        #expect(model.mixingTrayRevision == 1)

        // Calling refresh again without any tray mutation skips redundant FFI copy & CGImage rebuild.
        model.refreshMixingTrayImage()
        #expect(model.mixingTrayRevision == 1)

        // Marking dirty allows the next refresh to re-render.
        model.markMixingTrayDirty()
        model.refreshMixingTrayImage()
        #expect(model.mixingTrayRevision == 2)
    }

    // MARK: - P2 #12: AvppPreviewReader Subsampled Thumbnail Decode

    @Test("AvppPreviewReader.thumbnailImage downscales directly via ImageIO without upscaling")
    func avppPreviewReaderSubsampledThumbnail() throws {
        let tempDir = try makeTempDir(prefix: "thumb")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pngURL = tempDir.appendingPathComponent("preview.png")
        try writePNG(to: pngURL, width: 512, height: 256, r: 220, g: 80, b: 60)
        let pngBytes = Array(try Data(contentsOf: pngURL))

        let avppURL = tempDir.appendingPathComponent("obra.avpp")
        try Data(storedZip(name: "preview.png", payload: pngBytes)).write(to: avppURL)

        let smallThumb = try AvppPreviewReader.thumbnailImage(at: avppURL, maxPixelSize: 128)
        #expect(smallThumb.width == 128)
        #expect(smallThumb.height == 64)

        // Requesting larger than native dimensions must not upscale.
        let largeThumb = try AvppPreviewReader.thumbnailImage(at: avppURL, maxPixelSize: 1024)
        #expect(largeThumb.width == 512)
        #expect(largeThumb.height == 256)
    }

    @Test("ReferenceImageModel preserves zoom/pan across close+reopen, deduplicates opens, and prefers referenceImageURL over stale bookmark")
    @MainActor
    func referenceImagePreservesViewportAndHonorsUnbookmarkedURL() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults(prefix: "ref-viewport")
        let tempDir = try makeTempDir(prefix: "ref-viewport")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let imgA = tempDir.appendingPathComponent("ref-a.png")
        let imgB = tempDir.appendingPathComponent("ref-b.png")
        try writePNG(to: imgA, width: 128, height: 128, r: 220, g: 40, b: 40)
        try writePNG(to: imgB, width: 128, height: 128, r: 30, g: 195, b: 70)

        let refModel = ReferenceImageModel(userDefaults: defaults)
        refModel.loadReferenceImageAsync(from: imgA, persistBookmark: true)
        #expect(await waitUntil { refModel.referenceImage != nil })

        // User zooms & pans on imgA, closes panel, and reopens (with overlapping restore calls).
        refModel.referenceZoom = 2.4
        refModel.referencePanOffset = CGSize(width: 42, height: -18)
        refModel.evictDisplayCachesOnPanelClose()
        refModel.restoreSavedReferenceImageAsync()
        refModel.restoreSavedReferenceImageAsync() // Overlapping .onAppear call must deduplicate.
        #expect(await waitUntil { refModel.referenceImage != nil })
        #expect(abs(refModel.referenceZoom - 2.4) < 1e-6)
        #expect(refModel.referencePanOffset == CGSize(width: 42, height: -18))

        // Load imgB without persisting bookmark while imgA's bookmark remains in UserDefaults.
        refModel.loadReferenceImageAsync(from: imgB, persistBookmark: false)
        #expect(await waitUntil {
            refModel.referenceImageURL?.standardizedFileURL == imgB.standardizedFileURL
                && refModel.referenceSamplingBitmap != nil
        })
        refModel.referenceZoom = 1.75
        refModel.evictDisplayCachesOnPanelClose()

        // Reopen must reload imgB (not revert to stale imgA bookmark) and preserve zoom.
        refModel.restoreSavedReferenceImageAsync()
        #expect(await waitUntil { refModel.referenceImage != nil && refModel.referenceSamplingBitmap != nil })
        #expect(refModel.referenceImageURL?.standardizedFileURL == imgB.standardizedFileURL)
        #expect(abs(refModel.referenceZoom - 1.75) < 1e-6)
        let sampled = try #require(refModel.sampleAverage5x5(atNormalized: CGPoint(x: 0.5, y: 0.5)))
        #expect(sampled.g > 0.60 && sampled.r < 0.35)
    }

    @Test("saveDocumentAsync preserves dirty state when a new edit arrives while save is in flight")
    @MainActor
    func saveDocumentAsyncPreservesConcurrentEdits() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults(prefix: "save-race")
        let tempDir = try makeTempDir(prefix: "save-race")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        var controllerBox: DocumentController?
        let handlers = DocumentFileIOHandlers(
            saveAsync: { _ in
                // Simulate a buffered stroke flushing right as save finishes.
                controllerBox?.markDocumentDirty()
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
            recentDocumentsStore: RecentDocumentsStore(
                defaults: defaults,
                storageKey: "test.save.race.recents",
                requireExistingFiles: false
            ),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir),
            ioHandlers: handlers,
            systemRecentDocumentRecorder: { _ in }
        )
        controllerBox = controller

        controller.markDocumentDirty()
        let saveURL = tempDir.appendingPathComponent("concurrent.avpp")
        let outcome = await controller.saveDocumentAsync(to: saveURL)
        if case .failure(let error) = outcome {
            Issue.record("Unexpected save failure: \(error)")
        }
        #expect(controller.currentDocumentURL == saveURL.standardizedFileURL)
        #expect(controller.hasUnsavedChanges, "Edit landing during saveAsync must not be wiped")
        #expect(controller.hasUnautosavedChanges)
    }

    @Test("RecentDocumentsStore.storedRecentURLs caps deduplicated paths at maxCount without disk I/O")
    func storedRecentURLsCapsAtMaxCount() {
        let (defaults, suiteName) = makeIsolatedDefaults(prefix: "recents-cap")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let key = "test.stored.cap"
        let rawPaths = (1...12).map { "/tmp/nonexistent-avpp/obra-\($0).avpp" }
        defaults.set(rawPaths, forKey: key)

        let store = RecentDocumentsStore(defaults: defaults, storageKey: key, requireExistingFiles: true)
        let stored = store.storedRecentURLs()
        #expect(stored.count == RecentDocumentsStore.maxCount)
        #expect(stored.first?.lastPathComponent == "obra-1.avpp")
        #expect(stored.last?.lastPathComponent == "obra-8.avpp")
    }
}
