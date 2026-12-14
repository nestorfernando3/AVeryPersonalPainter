import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import os

/// Encodes the chronological PNG frames written by `engine_export_timelapse_frames`
/// (`frame_00000.png` … `frame_{n-1}.png`, sRGB) into an H.264 QuickTime movie with AVFoundation.
///
/// Runs cooperatively via Swift Concurrency (without blocking cooperative pool threads), writes to
/// a sibling temporary `.mov`, and atomically promotes it over `movieURL` only after `finishWriting`
/// completes cleanly so pre-existing exports survive failures or user cancellation untouched.
public enum TimelapseMovieWriter {
    public struct Options: Sendable, Equatable {
        /// Playback rate of the history steps.
        public var framesPerSecond: Int32
        /// How long the finished painting stays on screen at the end.
        public var holdFinalFrameSeconds: Double

        public init(framesPerSecond: Int32 = 8, holdFinalFrameSeconds: Double = 2.0) {
            self.framesPerSecond = max(1, framesPerSecond)
            self.holdFinalFrameSeconds = holdFinalFrameSeconds.isFinite ? max(0, holdFinalFrameSeconds) : 0
        }
    }

    public enum WriterError: Error, LocalizedError, Equatable, Sendable {
        case noFrames
        case unreadableFrame(String)
        case writerFailed(String)

        public var errorDescription: String? {
            switch self {
            case .noFrames:
                StudioL10n.string("El historial no tiene pasos para el time-lapse.")
            case .unreadableFrame(let name):
                StudioL10n.string("No se pudo leer el fotograma \(name).")
            case .writerFailed(let detail):
                StudioL10n.string("AVFoundation no pudo escribir el vídeo: \(detail)")
            }
        }
    }

    /// Chronological frame file name, matching the engine's `timelapse_frame_name`.
    public static func frameName(_ index: Int) -> String {
        String(format: "frame_%05d.png", index)
    }

    public static func encode(
        frameDirectory: URL,
        frameCount: Int,
        width: Int,
        height: Int,
        to movieURL: URL,
        options: Options = Options(),
        isCancelled: (@Sendable () -> Bool)? = nil,
        onProgress: (@Sendable (_ encodedFrames: Int, _ totalFrames: Int) -> Void)? = nil
    ) async throws {
        guard frameCount > 0, width > 0, height > 0 else { throw WriterError.noFrames }
        try checkCancellation(isCancelled)

        let fm = FileManager.default
        let targetURL = movieURL.standardizedFileURL
        let parentDir = targetURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        } catch {
            throw WriterError.writerFailed(error.localizedDescription)
        }

        let tempURL = parentDir.appendingPathComponent(
            ".\(targetURL.lastPathComponent).\(UUID().uuidString).tmp.mov",
            isDirectory: false
        )
        defer { try? fm.removeItem(at: tempURL) }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: tempURL, fileType: .mov)
        } catch {
            throw WriterError.writerFailed(error.localizedDescription)
        }

        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            ]
        )
        guard writer.canAdd(input) else { throw WriterError.writerFailed("cannot add video input") }
        writer.add(input)
        guard writer.startWriting() else {
            throw WriterError.writerFailed(writer.error?.localizedDescription ?? "startWriting")
        }
        writer.startSession(atSourceTime: .zero)

        let fps = options.framesPerSecond
        let holdFrames = Int64((options.holdFinalFrameSeconds * Double(fps)).rounded())
        do {
            let pump = MediaReadyFramePump(
                frameDirectory: frameDirectory,
                frameCount: frameCount,
                width: width,
                height: height,
                fps: fps,
                holdFrames: holdFrames,
                input: input,
                adaptor: adaptor,
                writer: writer,
                isCancelled: isCancelled,
                onProgress: onProgress
            )
            try await pump.run()

            try checkCancellation(isCancelled)
            let endFrames = Int64(frameCount) + max(holdFrames, 0)
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(endFrames), timescale: fps))
            await finishWritingCooperatively(writer)
            try checkCancellation(isCancelled)

            switch writer.status {
            case .completed:
                break
            case .cancelled:
                throw CancellationError()
            case .failed, .writing, .unknown:
                throw WriterError.writerFailed(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")
            @unknown default:
                throw WriterError.writerFailed(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")
            }
        } catch {
            if writer.status == .writing {
                writer.cancelWriting()
            }
            throw error
        }

        do {
            if fm.fileExists(atPath: targetURL.path) {
                _ = try fm.replaceItemAt(targetURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: targetURL)
            }
        } catch {
            throw WriterError.writerFailed(error.localizedDescription)
        }
    }

    private static func checkCancellation(_ isCancelled: (@Sendable () -> Bool)?) throws {
        try Task.checkCancellation()
        if isCancelled?() == true {
            throw CancellationError()
        }
    }

    private static func finishWritingCooperatively(_ writer: AVAssetWriter) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                continuation.resume()
            }
        }
    }

    /// Event-driven `AVAssetWriterInput.requestMediaDataWhenReady(on:using:)` pump that decodes
    /// and appends each PNG frame inside an explicit `autoreleasepool` without 2 ms polling sleeps.
    ///
    /// Thread-safety: all AVFoundation/CoreVideo state is exclusively accessed on `writerQueue`,
    /// while cancellation and one-shot continuation resumption are synchronized via `lock`.
    private final class MediaReadyFramePump: @unchecked Sendable {
        private struct CompletionState {
            var continuation: CheckedContinuation<Void, any Error>?
            var completed: Bool = false
            var taskCancelled: Bool = false
        }

        private let frameDirectory: URL
        private let frameCount: Int
        private let width: Int
        private let height: Int
        private let fps: Int32
        private let holdFrames: Int64
        private let input: AVAssetWriterInput
        private let adaptor: AVAssetWriterInputPixelBufferAdaptor
        private let writer: AVAssetWriter
        private let isCancelled: (@Sendable () -> Bool)?
        private let onProgress: (@Sendable (_ encodedFrames: Int, _ totalFrames: Int) -> Void)?

        private let writerQueue = DispatchQueue(
            label: "org.averypersonalpainter.timelapse.mediaReady",
            qos: .userInitiated
        )
        private let lock = OSAllocatedUnfairLock<CompletionState>(initialState: CompletionState())

        private var nextFrameIndex: Int = 0
        private var finalHoldBuffer: CVPixelBuffer?
        private var didAppendHoldFrame: Bool = false

        init(
            frameDirectory: URL,
            frameCount: Int,
            width: Int,
            height: Int,
            fps: Int32,
            holdFrames: Int64,
            input: AVAssetWriterInput,
            adaptor: AVAssetWriterInputPixelBufferAdaptor,
            writer: AVAssetWriter,
            isCancelled: (@Sendable () -> Bool)?,
            onProgress: (@Sendable (_ encodedFrames: Int, _ totalFrames: Int) -> Void)?
        ) {
            self.frameDirectory = frameDirectory
            self.frameCount = frameCount
            self.width = width
            self.height = height
            self.fps = fps
            self.holdFrames = holdFrames
            self.input = input
            self.adaptor = adaptor
            self.writer = writer
            self.isCancelled = isCancelled
            self.onProgress = onProgress
        }

        func run() async throws {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    let alreadyCancelled: Bool = lock.withLock { state in
                        if state.taskCancelled || state.completed {
                            state.completed = true
                            return true
                        }
                        state.continuation = continuation
                        return false
                    }
                    if alreadyCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    // Dispatch `requestMediaDataWhenReady` on `writerQueue` so every AVFoundation
                    // interaction stays strictly serialized on `writerQueue` (never races `cancelWriting`).
                    writerQueue.async { [weak self] in
                        guard let self else { return }
                        let current = self.isStoppedOrCancelled()
                        guard !current.completed else { return }
                        if current.cancelled || self.isCancelled?() == true {
                            self.finish(with: .failure(CancellationError()))
                            return
                        }
                        if self.failIfWriterNotWriting() {
                            return
                        }
                        self.input.requestMediaDataWhenReady(on: self.writerQueue) { [weak self] in
                            self?.drainReadyMedia()
                        }
                    }
                }
            } onCancel: {
                self.signalTaskCancelled()
            }
        }

        private func signalTaskCancelled() {
            lock.withLock { state in
                state.taskCancelled = true
            }
            writerQueue.async { [weak self] in
                self?.drainReadyMedia()
            }
        }

        private func isStoppedOrCancelled() -> (completed: Bool, cancelled: Bool) {
            lock.withLock { ($0.completed, $0.taskCancelled) }
        }

        @discardableResult
        private func failIfWriterNotWriting() -> Bool {
            switch writer.status {
            case .writing:
                return false
            case .failed:
                finish(with: .failure(WriterError.writerFailed(writer.error?.localizedDescription ?? "failed")))
                return true
            case .cancelled:
                finish(with: .failure(CancellationError()))
                return true
            case .completed, .unknown:
                finish(with: .failure(WriterError.writerFailed("unexpected writer status \(writer.status.rawValue)")))
                return true
            @unknown default:
                finish(with: .failure(WriterError.writerFailed("unexpected writer status \(writer.status.rawValue)")))
                return true
            }
        }

        private func finish(with result: Result<Void, any Error>) {
            finalHoldBuffer = nil
            let continuation: CheckedContinuation<Void, any Error>? = lock.withLock { state in
                guard !state.completed else { return nil }
                state.completed = true
                let cont = state.continuation
                state.continuation = nil
                return cont
            }
            guard let continuation else { return }
            switch result {
            case .success:
                input.markAsFinished()
                continuation.resume()
            case .failure(let error):
                if writer.status == .writing {
                    writer.cancelWriting()
                }
                continuation.resume(throwing: error)
            }
        }

        private func drainReadyMedia() {
            let status = isStoppedOrCancelled()
            guard !status.completed else { return }
            if status.cancelled || isCancelled?() == true {
                finish(with: .failure(CancellationError()))
                return
            }
            // Check writer status BEFORE the `isReadyForMoreMediaData` loop: when AVAssetWriter
            // fails or cancels, `isReadyForMoreMediaData` becomes `false` and would otherwise skip
            // the loop without ever resuming the continuation.
            if failIfWriterNotWriting() {
                return
            }

            while input.isReadyForMoreMediaData {
                let current = isStoppedOrCancelled()
                guard !current.completed else { return }
                if current.cancelled || isCancelled?() == true {
                    finish(with: .failure(CancellationError()))
                    return
                }
                if failIfWriterNotWriting() {
                    return
                }

                if nextFrameIndex < frameCount {
                    let index = nextFrameIndex
                    let keepForHold = holdFrames > 0 && index == frameCount - 1
                    let url = frameDirectory.appendingPathComponent(TimelapseMovieWriter.frameName(index))
                    do {
                        try autoreleasepool {
                            let buffer = try TimelapseMovieWriter.pixelBuffer(
                                for: url,
                                adaptor: adaptor,
                                width: width,
                                height: height
                            )
                            let pts = CMTime(value: CMTimeValue(index), timescale: fps)
                            guard adaptor.append(buffer, withPresentationTime: pts) else {
                                if writer.status == .cancelled {
                                    throw CancellationError()
                                }
                                throw WriterError.writerFailed(writer.error?.localizedDescription ?? "append failed")
                            }
                            if keepForHold {
                                finalHoldBuffer = buffer
                            }
                        }
                    } catch {
                        finish(with: .failure(error))
                        return
                    }
                    nextFrameIndex += 1
                    onProgress?(index + 1, frameCount)

                    // Finish immediately once the last required frame is appended (no extra
                    // `isReadyForMoreMediaData` callback needed when no hold frame follows).
                    if nextFrameIndex == frameCount && holdFrames <= 0 {
                        if isStoppedOrCancelled().cancelled || isCancelled?() == true {
                            finish(with: .failure(CancellationError()))
                        } else {
                            finish(with: .success(()))
                        }
                        return
                    }
                } else if holdFrames > 0 && !didAppendHoldFrame {
                    if let buffer = finalHoldBuffer {
                        let holdTime = CMTime(value: CMTimeValue(Int64(frameCount - 1) + holdFrames), timescale: fps)
                        let appended = autoreleasepool {
                            adaptor.append(buffer, withPresentationTime: holdTime)
                        }
                        finalHoldBuffer = nil
                        guard appended else {
                            if writer.status == .cancelled {
                                finish(with: .failure(CancellationError()))
                            } else {
                                finish(with: .failure(WriterError.writerFailed(writer.error?.localizedDescription ?? "append failed")))
                            }
                            return
                        }
                    }
                    didAppendHoldFrame = true
                    finish(with: .success(()))
                    return
                } else {
                    finish(with: .success(()))
                    return
                }
            }
        }
    }

    private static func pixelBuffer(
        for url: URL,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        width: Int,
        height: Int
    ) throws -> CVPixelBuffer {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        let imageOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, imageOptions as CFDictionary)
        else {
            throw WriterError.unreadableFrame(url.lastPathComponent)
        }
        var maybeBuffer: CVPixelBuffer?
        if let pool = adaptor.pixelBufferPool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &maybeBuffer)
        }
        if maybeBuffer == nil {
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &maybeBuffer)
        }
        guard let buffer = maybeBuffer else { throw WriterError.writerFailed("pixel buffer allocation") }
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            throw WriterError.writerFailed("bitmap context")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }
}
