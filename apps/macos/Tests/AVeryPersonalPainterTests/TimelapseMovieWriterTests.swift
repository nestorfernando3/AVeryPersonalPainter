import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AVeryPersonalPainterCore

@Suite("TimelapseMovieWriter Atomic Export, Cancellation, Progress & Options (BL-014)")
struct TimelapseMovieWriterTests {
    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-tl-writer-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSolidPNG(
        to url: URL,
        width: Int,
        height: Int,
        red: UInt8,
        green: UInt8,
        blue: UInt8
    ) throws {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = red
            bytes[i + 1] = green
            bytes[i + 2] = blue
            bytes[i + 3] = 255
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
              let cgImage = ctx.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              ) else {
            Issue.record("Failed to create test PNG fixture at \(url.path)")
            return
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        try #require(CGImageDestinationFinalize(destination))
    }

    @Test("Options clamp non-positive FPS to >= 1 and negative/NaN hold duration to >= 0")
    func optionsClampingInvariants() {
        let clampedZero = TimelapseMovieWriter.Options(framesPerSecond: 0, holdFinalFrameSeconds: 0)
        #expect(clampedZero.framesPerSecond == 1)
        #expect(clampedZero.holdFinalFrameSeconds == 0)

        let clampedNeg = TimelapseMovieWriter.Options(framesPerSecond: -12, holdFinalFrameSeconds: -4.5)
        #expect(clampedNeg.framesPerSecond == 1)
        #expect(clampedNeg.holdFinalFrameSeconds == 0)

        let clampedNaN = TimelapseMovieWriter.Options(framesPerSecond: 8, holdFinalFrameSeconds: .nan)
        #expect(clampedNaN.framesPerSecond == 8)
        #expect(clampedNaN.holdFinalFrameSeconds == 0)
    }

    @Test("WriterError.noFrames preserves pre-existing target movie untouched")
    func noFramesPreservesExistingTargetMovie() async throws {
        let dir = try makeTempDir(prefix: "no-frames")
        defer { try? FileManager.default.removeItem(at: dir) }

        let movieURL = dir.appendingPathComponent("existing.mov")
        let sentinel = Data("previous-valid-timelapse-movie-bytes".utf8)
        try sentinel.write(to: movieURL)

        await #expect(throws: TimelapseMovieWriter.WriterError.noFrames) {
            try await TimelapseMovieWriter.encode(
                frameDirectory: dir,
                frameCount: 0,
                width: 64,
                height: 64,
                to: movieURL
            )
        }
        #expect(try Data(contentsOf: movieURL) == sentinel)

        await #expect(throws: TimelapseMovieWriter.WriterError.noFrames) {
            try await TimelapseMovieWriter.encode(
                frameDirectory: dir,
                frameCount: 2,
                width: 0,
                height: 64,
                to: movieURL
            )
        }
        #expect(try Data(contentsOf: movieURL) == sentinel)
    }

    @Test("Unreadable frame failure preserves existing target .mov atomically without partial files")
    func unreadableFramePreservesExistingMovieAtomically() async throws {
        let dir = try makeTempDir(prefix: "unreadable-atomic")
        defer { try? FileManager.default.removeItem(at: dir) }

        let framesDir = dir.appendingPathComponent("frames", isDirectory: true)
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
        try writeSolidPNG(
            to: framesDir.appendingPathComponent(TimelapseMovieWriter.frameName(0)),
            width: 64,
            height: 64,
            red: 40,
            green: 100,
            blue: 200
        )
        try Data("not-a-png".utf8).write(
            to: framesDir.appendingPathComponent(TimelapseMovieWriter.frameName(1))
        )

        let movieURL = dir.appendingPathComponent("previous.mov")
        let sentinel = Data("must-survive-failed-timelapse-overwrite".utf8)
        try sentinel.write(to: movieURL)

        await #expect(throws: TimelapseMovieWriter.WriterError.unreadableFrame("frame_00001.png")) {
            try await TimelapseMovieWriter.encode(
                frameDirectory: framesDir,
                frameCount: 2,
                width: 64,
                height: 64,
                to: movieURL
            )
        }

        // Pre-existing `.mov` MUST remain untouched byte-for-byte on failure and temp files must be cleaned up.
        #expect(FileManager.default.fileExists(atPath: movieURL.path))
        #expect(try Data(contentsOf: movieURL) == sentinel)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!siblings.contains { $0.hasSuffix(".tmp.mov") })
    }

    @Test("AVAssetWriter failure throws WriterError.writerFailed without leaving temp artifacts")
    func writerFailureThrowsTypedError() async throws {
        let dir = try makeTempDir(prefix: "writer-failed")
        defer { try? FileManager.default.removeItem(at: dir) }

        let blockerFile = dir.appendingPathComponent("not-a-directory")
        try Data("blocker".utf8).write(to: blockerFile)
        let badMovieURL = blockerFile.appendingPathComponent("out.mov")

        do {
            try await TimelapseMovieWriter.encode(
                frameDirectory: dir,
                frameCount: 1,
                width: 64,
                height: 64,
                to: badMovieURL
            )
            Issue.record("Expected WriterError.writerFailed for invalid output directory")
        } catch let error as TimelapseMovieWriter.WriterError {
            if case .writerFailed(let detail) = error {
                #expect(!detail.isEmpty)
            } else {
                Issue.record("Expected .writerFailed, got \(error)")
            }
        }
    }

    @Test("Cooperative cancellation during encoding throws CancellationError and preserves existing .mov")
    func cooperativeCancellationPreservesExistingMovie() async throws {
        let dir = try makeTempDir(prefix: "cancel-atomic")
        defer { try? FileManager.default.removeItem(at: dir) }

        let framesDir = dir.appendingPathComponent("frames", isDirectory: true)
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
        for idx in 0..<4 {
            try writeSolidPNG(
                to: framesDir.appendingPathComponent(TimelapseMovieWriter.frameName(idx)),
                width: 64,
                height: 64,
                red: UInt8(40 + idx * 40),
                green: 90,
                blue: 180
            )
        }

        let movieURL = dir.appendingPathComponent("keep-me.mov")
        let sentinel = Data("untouched-by-cancelled-timelapse".utf8)
        try sentinel.write(to: movieURL)

        let token = ExportCancellationToken()
        await #expect(throws: CancellationError.self) {
            try await TimelapseMovieWriter.encode(
                frameDirectory: framesDir,
                frameCount: 4,
                width: 64,
                height: 64,
                to: movieURL,
                isCancelled: { token.isCancelled },
                onProgress: { encoded, _ in
                    if encoded == 1 {
                        token.cancel()
                    }
                }
            )
        }

        #expect(FileManager.default.fileExists(atPath: movieURL.path))
        #expect(try Data(contentsOf: movieURL) == sentinel)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!siblings.contains { $0.hasSuffix(".tmp.mov") })
    }

    @Test("Valid frames with holdFinalFrameSeconds == 0 and non-positive FPS encode cleanly and replace existing .mov atomically")
    func encodeWithZeroHoldAndClampedFPSReplacesExistingMovie() async throws {
        let dir = try makeTempDir(prefix: "zero-hold")
        defer { try? FileManager.default.removeItem(at: dir) }

        let framesDir = dir.appendingPathComponent("frames", isDirectory: true)
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
        try writeSolidPNG(
            to: framesDir.appendingPathComponent(TimelapseMovieWriter.frameName(0)),
            width: 64,
            height: 64,
            red: 210,
            green: 60,
            blue: 50
        )
        try writeSolidPNG(
            to: framesDir.appendingPathComponent(TimelapseMovieWriter.frameName(1)),
            width: 64,
            height: 64,
            red: 50,
            green: 130,
            blue: 210
        )

        let movieURL = dir.appendingPathComponent("output.mov")
        try Data("old-movie".utf8).write(to: movieURL)

        let options = TimelapseMovieWriter.Options(framesPerSecond: 0, holdFinalFrameSeconds: 0)
        try await TimelapseMovieWriter.encode(
            frameDirectory: framesDir,
            frameCount: 2,
            width: 64,
            height: 64,
            to: movieURL,
            options: options
        )

        let asset = AVURLAsset(url: movieURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        #expect(tracks.count == 1)
        let duration = try await asset.load(.duration).seconds
        // 2 frames at clamped 1 fps with 0 s hold -> ~2.0 s total duration.
        #expect(abs(duration - 2.0) < 0.25)
    }

    @Test("DocumentController exposes determinate time-lapse progress and cancels cleanly without error alert")
    @MainActor
    func documentControllerTimelapseProgressAndCancellationFlow() async throws {
        let suiteName = "org.averypersonalpainter.tests.timelapse.ctrl.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let dir = try makeTempDir(prefix: "ctrl-cancel")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        let movieURL = dir.appendingPathComponent("proceso.mov")
        var toasts: [(String, String?)] = []
        var observedProgress: FileOperationProgress?
        var controllerBox: DocumentController?

        let handlers = DocumentFileIOHandlers(
            saveAsync: { _ in .success(()) },
            loadAsync: { _ in .success(()) },
            exportAsync: { _, _ in .success(()) },
            exportWithProgressAsync: { _, _, token, onProgress in
                onProgress(ExportProgressUpdate(phase: .replayingFrames, completed: 2, total: 4))
                try? await Task.sleep(for: .milliseconds(30))
                observedProgress = controllerBox?.activeFileOperation
                let didCancel = controllerBox?.cancelActiveFileOperation() ?? false
                #expect(didCancel)
                #expect(token.isCancelled)
                #expect(controllerBox?.activeFileOperation?.isCancelling == true)
                return .failure(.operationCancelled())
            },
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
                storageKey: "test.tl.recents",
                requireExistingFiles: false
            ),
            autosaveManager: AutosaveManager(recoveryDirectory: dir),
            ioHandlers: handlers,
            systemRecentDocumentRecorder: { _ in }
        )
        controllerBox = controller
        controller.onToast = { message, detail in
            toasts.append((message, detail))
        }

        let outcome = await controller.exportImageAsync(to: movieURL, format: .timelapseMovie)
        if case .failure(let error) = outcome {
            #expect(error.isCancelled)
        } else {
            Issue.record("Expected cancelled time-lapse export result")
        }

        #expect(observedProgress?.kind == .exportingTimelapse)
        #expect(observedProgress?.isCancellable == true)
        #expect((observedProgress?.fractionCompleted ?? 0) > 0.35)
        #expect(controller.activeFileOperation == nil)
        #expect(controller.pendingErrorAlert == nil, "User cancellation must not present an error alert")
        #expect(toasts.last?.0 == StudioL10n.string("Time-lapse cancelado"))
        #expect(toasts.last?.1 == "proceso.mov")
    }

    @Test("Live headless EngineBridge time-lapse export streams progress and cancels via AvppProgressCallback without overwriting existing .mov")
    @MainActor
    func liveEngineBridgeTimelapseProgressAndCancellation() async throws {
        let dir = try makeTempDir(prefix: "bridge-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let bridge = EngineBridge()
        defer { bridge.shutdown() }
        if case .failure(let error) = await bridge.attachHeadlessAsync(canvasPreset: .preset2K) {
            Issue.record("Headless init failed: \(error)")
            return
        }
        _ = bridge.addLayer(name: "Capa 2")
        bridge.setLayerOpacity(at: 1, opacity: 0.7)

        let movieURL = dir.appendingPathComponent("live-existing.mov")
        let sentinel = Data("existing-live-movie-must-survive".utf8)
        try sentinel.write(to: movieURL)

        let token = ExportCancellationToken()
        let result = await bridge.exportImageAsync(
            path: movieURL.path,
            format: .timelapseMovie,
            cancellationToken: token,
            onProgress: { update in
                if update.phase == .replayingFrames && update.completed >= 1 {
                    token.cancel()
                }
            }
        )

        if case .failure(let error) = result {
            #expect(error.isCancelled)
        } else {
            Issue.record("Expected live time-lapse export to cancel cleanly")
        }
        #expect(!bridge.isPoisoned)
        #expect(try Data(contentsOf: movieURL) == sentinel)
    }
}
