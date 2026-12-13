import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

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
        do {
            var lastBuffer: CVPixelBuffer?
            for index in 0..<frameCount {
                try checkCancellation(isCancelled)
                let url = frameDirectory.appendingPathComponent(frameName(index))
                let buffer = try pixelBuffer(for: url, adaptor: adaptor, width: width, height: height)
                try await append(
                    buffer,
                    at: CMTime(value: CMTimeValue(index), timescale: fps),
                    input: input,
                    adaptor: adaptor,
                    writer: writer,
                    isCancelled: isCancelled
                )
                lastBuffer = buffer
                onProgress?(index + 1, frameCount)
            }
            // Hold the finished painting: one extra sample at the end of the hold interval.
            let holdFrames = Int64((options.holdFinalFrameSeconds * Double(fps)).rounded())
            if holdFrames > 0, let lastBuffer {
                try checkCancellation(isCancelled)
                try await append(
                    lastBuffer,
                    at: CMTime(value: CMTimeValue(Int64(frameCount - 1) + holdFrames), timescale: fps),
                    input: input,
                    adaptor: adaptor,
                    writer: writer,
                    isCancelled: isCancelled
                )
            }

            try checkCancellation(isCancelled)
            input.markAsFinished()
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

    private static func append(
        _ buffer: CVPixelBuffer,
        at time: CMTime,
        input: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        writer: AVAssetWriter,
        isCancelled: (@Sendable () -> Bool)?
    ) async throws {
        while !input.isReadyForMoreMediaData {
            try checkCancellation(isCancelled)
            switch writer.status {
            case .writing:
                break
            case .failed:
                throw WriterError.writerFailed(writer.error?.localizedDescription ?? "failed")
            case .cancelled:
                throw CancellationError()
            case .completed, .unknown:
                throw WriterError.writerFailed("unexpected writer status \(writer.status.rawValue)")
            @unknown default:
                throw WriterError.writerFailed("unexpected writer status \(writer.status.rawValue)")
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        guard adaptor.append(buffer, withPresentationTime: time) else {
            if writer.status == .cancelled {
                throw CancellationError()
            }
            throw WriterError.writerFailed(writer.error?.localizedDescription ?? "append failed")
        }
    }

    private static func pixelBuffer(
        for url: URL,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        width: Int,
        height: Int
    ) throws -> CVPixelBuffer {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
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
